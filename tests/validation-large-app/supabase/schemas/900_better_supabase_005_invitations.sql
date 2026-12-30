-- better-supabase module: invitations
-- @bsb-block invitations@2 managed
-- @bsb-hash sha256:dbff5178d7d84a0affdbb701e3eb63aa3ae40e37a8bf4232eaf5349b12be2507
-- invite_member(tenant, email, role) returns a single-use token whose hash is stored; accept_invitation(token) checks the signed-in user's confirmed email and, again, the inviter's authority. Roles follow the access model; a null tenant invites to a platform role, stored in platform_invitations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- large_app.organization_invitations is the app's table, and it has every column this block needs.
create unique index if not exists invitations_open_email_idx
  on "large_app"."organization_invitations" ("organization_id", lower("email"))
  where "accepted_at" is null and "declined_at" is null;

create index if not exists invitations_tenant_created_idx
  on "large_app"."organization_invitations" ("organization_id", "created_at");

create trigger bsb_updated_at
  before update on "large_app"."organization_invitations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create index if not exists invitations_invited_by_idx
  on "large_app"."organization_invitations" ("invited_by");

create or replace function "better_supabase"."revoke_orphaned_invitation"()
  returns trigger
  language plpgsql
  set search_path = ''
  as $$
begin
  if new."accepted_at" is null and new."declined_at" is null then
    new."expires_at" := least(new."expires_at", now());
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."revoke_orphaned_invitation"()
  from public, anon, authenticated;

create trigger "bsb_invitation_inviter_removed"
  before update of "invited_by" on "large_app"."organization_invitations"
  for each row
  when (old."invited_by" is not null and new."invited_by" is null)
  execute function "better_supabase"."revoke_orphaned_invitation"();

alter table "large_app"."organization_invitations"
  enable row level security;

grant select on "large_app"."organization_invitations" to authenticated;

grant all on "large_app"."organization_invitations" to service_role;

-- PL/pgSQL resolves tenant_ids_with when it runs, so this file installs
-- before the access module's.
create or replace function "better_supabase"."invitation_tenant_ids"()
  returns setof uuid
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  return query select better_supabase.tenant_ids_with('members.invite');
end;
$$;

revoke execute on function "better_supabase"."invitation_tenant_ids"() from public, anon;

grant execute on function "better_supabase"."invitation_tenant_ids"() to authenticated, service_role;

-- Invitations to a platform role (the catalog model's platform assignments).
-- large_app.organization_invitations is the app's table, and it has every column this block needs.
create unique index if not exists invitations_platform_open_email_idx
  on "large_app"."organization_invitations" (lower("email"))
  where "accepted_at" is null and "declined_at" is null and "organization_id" is null;

-- large_app.organization_invitations already gets the same index as invitations_invited_by_idx, so this block adds no platform_invitations_invited_by_idx.

alter table "large_app"."organization_invitations"
  enable row level security;

grant select on "large_app"."organization_invitations" to authenticated;

grant all on "large_app"."organization_invitations" to service_role;

create or replace function "better_supabase"."platform_invitations_readable"()
  returns boolean
  language plpgsql
  stable
  set search_path = ''
  as $$
begin
  return (select coalesce(better_supabase.is_platform('platform.invite'), false));
end;
$$;

revoke execute on function "better_supabase"."platform_invitations_readable"() from public, anon;

grant execute
  on function "better_supabase"."platform_invitations_readable"()
  to authenticated, service_role;

-- Tenant and platform invitations share "large_app"."organization_invitations", so one policy reads both.
create policy bsb_invitations_read on "large_app"."organization_invitations"
  for select
  to authenticated
  using
    ("organization_id" = any(array(select "better_supabase"."invitation_tenant_ids"())) or (select
    "better_supabase"."platform_invitations_readable"()));

-- blocks.invitations.options.platformRoles.through.where names the
-- platform roles. Every write to "large_app"."user_roles" stores one of them,
-- whoever writes it: a client policy, the service role or an admin connection.
create or replace function "better_supabase"."platform_role_scope"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if new."role_id" is not null and not exists (
    select 1 from "large_app"."roles" r
    where r."id" = better_supabase.try_column_type(new."role_id"::text, (null::"large_app"."roles")."id") and (r.scope = 'system')
  ) then
    raise exception 'Role % is not a platform role', new."role_id"
      using errcode = '23514', hint = 'PLATFORM_ROLE_SCOPE';
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."platform_role_scope"()
  from public, anon, authenticated;

create trigger "bsb_role_scope"
  before insert or update of "role_id" on "large_app"."user_roles"
  for each row
  execute function "better_supabase"."platform_role_scope"();

-- The keys an invitation_preview_extra(invitation uuid) hook returns for an
-- invitation, such as a role's display name; {} without the hook. The
-- module's functions merge them into every invitation they return.
create or replace function "better_supabase"."invitation_extra" (
  invitation uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  hook regprocedure := to_regprocedure('"public"."invitation_preview_extra"(uuid)');
  extra jsonb;
begin
  if hook is null or invitation is null then
    return '{}'::jsonb;
  end if;
  -- Not a literal name, so plpgsql_check passes without the hook.
  execute format('select %s($1)', hook::oid::regproc) into extra using invitation;
  return coalesce(extra, '{}'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."invitation_extra"(uuid)
  from public, anon, authenticated;

-- Invites email to tenant (null: a platform invitation) with role, a catalog
-- role id or key under blocks.permissions.model 'catalog'. Returns the invitation
-- and its token; only the token's hash is stored. An open invitation for
-- the same email is replaced.

create or replace function "better_supabase"."invite_member" (
  tenant        uuid,
  invitee_email text,
  invitee_role  text,
  valid_for     interval default '7 days',
  prefill       jsonb    default '{}'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  token text := encode(extensions.gen_random_bytes(24), 'hex');
  created "large_app"."organization_invitations";
  platform_created "large_app"."organization_invitations";
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if valid_for is null or valid_for <= interval '0' or valid_for > '30 days'::interval then
    raise exception 'An invitation is valid for at most %', '30 days' using errcode = '22023', hint = 'INVITATION_VALIDITY';
  end if;
  if tenant is null then
    if not service and not (select coalesce(better_supabase.is_platform('platform.invite'), false)) then
      raise exception 'Not allowed to invite platform users' using errcode = '42501', hint = 'INVITATION_FORBIDDEN';
    end if;
    if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
      raise exception 'Unknown platform role %', invitee_role using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
    end if;
    -- No platform role ceiling: holding the invite permission is enough.
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_invitation_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using tenant, invitee_email, invitee_role;
    end if;
  end;
    delete from "large_app"."organization_invitations" i
    where lower(i."email") = lower(btrim(invitee_email)) and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null;
    insert into "large_app"."organization_invitations" ("email", "role_id", "token", "invited_by", "expires_at", "prefill")
    values (lower(btrim(invitee_email)), (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1), token, auth.uid(), now() + valid_for, coalesce(prefill, '{}'))
    returning * into platform_created;
    perform "better_supabase".emit_event('invitation.created', jsonb_build_object('invitationId', platform_created."id", 'organizationId', null, 'email', platform_created."email", 'role', platform_created."role_id"), 'invitations/' || platform_created."id"::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.created',
    category => 'membership',
    target_type => 'invitation',
    record_id => platform_created."id"::text,
    metadata => jsonb_build_object('invitationId', platform_created."id", 'organizationId', null, 'email', platform_created."email", 'role', platform_created."role_id")
  );
    return (jsonb_build_object(
    'id', platform_created."id",
    'tenant', null,
    'email', platform_created."email",
    'role', platform_created."role_id",
    'expires_at', platform_created."expires_at",
    'created_at', platform_created."created_at",
    'invited_by', platform_created."invited_by",
    'organization', null,
    'prefill', platform_created."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = platform_created."invited_by"),
    'token', token
  ) || "better_supabase"."invitation_extra"(platform_created."id"));
  end if;
  invitee_role := coalesce(invitee_role, 'member');
  if not service and not coalesce(better_supabase.member_can(auth.uid(), tenant, 'members.invite'), false) then
    raise exception 'Not allowed to invite members' using errcode = '42501', hint = 'INVITATION_FORBIDDEN';
  end if;
  if better_supabase.tenant_disabled(tenant) or not exists (select 1 from "large_app"."organizations" o where o."id" = tenant) then
    raise exception 'The organization is not active' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown role %', invitee_role using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  if not service and not better_supabase.can_assign(tenant, (select r."key"::text from "large_app"."roles" r where r."id"::text = (((select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1)))::text)) then
    raise exception 'That role is above your own' using errcode = '42501', hint = 'INVITATION_ROLE_FORBIDDEN';
  end if;
  if exists (
    select 1 from "large_app"."organization_users" m join auth.users u on u.id = m."user_id"
    where m."organization_id" = tenant and lower(u.email) = lower(btrim(invitee_email))
  ) then
    raise exception '% is already a member', invitee_email using errcode = '23505', hint = 'INVITATION_ALREADY_MEMBER';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_invitation_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using tenant, invitee_email, invitee_role;
    end if;
  end;
  delete from "large_app"."organization_invitations" i
  where i."organization_id" = tenant
    and lower(i."email") = lower(btrim(invitee_email))
    and i."accepted_at" is null and i."declined_at" is null;
  insert into "large_app"."organization_invitations" ("organization_id", "email", "role_id", "token", "invited_by", "expires_at", "prefill")
  values (tenant, lower(btrim(invitee_email)), (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1), token, auth.uid(), now() + valid_for, coalesce(prefill, '{}'))
  returning * into created;
  perform "better_supabase".emit_event('invitation.created', jsonb_build_object('invitationId', created."id", 'organizationId', tenant::text, 'email', created."email", 'role', created."role_id"), 'invitations/' || created."id"::text, (tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.created',
    category => 'membership',
    target_type => 'invitation',
    record_id => created."id"::text,
    tenant => (tenant)::uuid,
    metadata => jsonb_build_object('invitationId', created."id", 'organizationId', tenant::text, 'email', created."email", 'role', created."role_id")
  );
  return (jsonb_build_object(
    'id', created."id",
    'tenant', created."organization_id",
    'email', created."email",
    'role', created."role_id",
    'expires_at', created."expires_at",
    'created_at', created."created_at",
    'invited_by', created."invited_by",
    'organization', (select jsonb_build_object('id', o."id", 'name', o."name")
      from "large_app"."organizations" o where o."id" = created."organization_id"),
    'prefill', created."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = created."invited_by"),
    'token', token
  ) || "better_supabase"."invitation_extra"(created."id"));
end;
$$;

create or replace function "better_supabase"."create_invitation" (
  organization  uuid,
  invitee_email text,
  invitee_role  text     default 'member',
  valid_for     interval default '7 days'
)
  returns text
  language sql
  security invoker
  set search_path = ''
  as $$
  select "better_supabase"."invite_member"($1, $2, $3, $4) ->> 'token'
$$;

-- A new token and expiry for an open invitation; the old token stops working.
create or replace function "better_supabase"."resend_invitation" (
  invitation_id uuid,
  valid_for     interval default '7 days'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  token text := encode(extensions.gen_random_bytes(24), 'hex');
  updated "large_app"."organization_invitations";
  platform_updated "large_app"."organization_invitations";
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if valid_for is null or valid_for <= interval '0' or valid_for > '30 days'::interval then
    raise exception 'An invitation is valid for at most %', '30 days' using errcode = '22023', hint = 'INVITATION_VALIDITY';
  end if;
  update "large_app"."organization_invitations" i
  set "token" = token,
    "expires_at" = now() + valid_for
  where i."id" = invitation_id and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.member_can(auth.uid(), i."organization_id", 'members.invite'), false))
  returning * into updated;
  if updated."id" is null then
    update "large_app"."organization_invitations" i
    set "token" = token,
      "expires_at" = now() + valid_for
    where i."id" = invitation_id and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('platform.invite'), false)))
    returning * into platform_updated;
    if platform_updated."id" is not null then
      perform "better_supabase".emit_event('invitation.resent', jsonb_build_object('invitationId', platform_updated."id", 'organizationId', null, 'email', platform_updated."email"), 'invitations/' || platform_updated."id"::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.resent',
    category => 'membership',
    target_type => 'invitation',
    record_id => platform_updated."id"::text,
    metadata => jsonb_build_object('invitationId', platform_updated."id", 'organizationId', null, 'email', platform_updated."email")
  );
      return (jsonb_build_object(
    'id', platform_updated."id",
    'tenant', null,
    'email', platform_updated."email",
    'role', platform_updated."role_id",
    'expires_at', platform_updated."expires_at",
    'created_at', platform_updated."created_at",
    'invited_by', platform_updated."invited_by",
    'organization', null,
    'prefill', platform_updated."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = platform_updated."invited_by"),
    'token', token
  ) || "better_supabase"."invitation_extra"(platform_updated."id"));
    end if;
    raise exception 'No open invitation %', invitation_id using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  perform "better_supabase".emit_event('invitation.resent', jsonb_build_object('invitationId', updated."id", 'organizationId', updated."organization_id"::text, 'email', updated."email"), 'invitations/' || updated."id"::text, (updated."organization_id")::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.resent',
    category => 'membership',
    target_type => 'invitation',
    record_id => updated."id"::text,
    tenant => (updated."organization_id")::uuid,
    metadata => jsonb_build_object('invitationId', updated."id", 'organizationId', updated."organization_id"::text, 'email', updated."email")
  );
  return (jsonb_build_object(
    'id', updated."id",
    'tenant', updated."organization_id",
    'email', updated."email",
    'role', updated."role_id",
    'expires_at', updated."expires_at",
    'created_at', updated."created_at",
    'invited_by', updated."invited_by",
    'organization', (select jsonb_build_object('id', o."id", 'name', o."name")
      from "large_app"."organizations" o where o."id" = updated."organization_id"),
    'prefill', updated."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = updated."invited_by"),
    'token', token
  ) || "better_supabase"."invitation_extra"(updated."id"));
end;
$$;

-- Invites like invite_member when the tenant has a seat left: members counted
-- against the numeric `seats` entitlement, in one transaction. A plan without
-- a numeric seats value has no cap. It runs with the caller's rights: the
-- count sees the memberships the caller can read, the seats entitlement is
-- the member's read, and invite_member checks the invite permission.
create or replace function "better_supabase"."invite_within_seats" (
  tenant        uuid,
  invitee_email text,
  invitee_role  text,
  valid_for     interval default '7 days'
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  used integer;
  cap jsonb;
begin
  cap := null;
  select count(*) into used from "large_app"."organization_users" m where m."organization_id" = tenant;
  if cap is not null and jsonb_typeof(cap) = 'number' and used >= (cap #>> '{}')::numeric then
    raise exception 'The plan has no seat left' using errcode = '22023', hint = 'INVITATION_NO_SEAT';
  end if;
  return "better_supabase"."invite_member"(tenant, invitee_email, invitee_role, valid_for);
end;
$$;

-- resend_invitation for up to 1000 invitations in one call, all or nothing;
-- returns each invitation with its new token, in the order given.
create or replace function "better_supabase"."resend_invitations" (
  invitation_ids uuid[],
  valid_for      interval default '7 days'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_sent jsonb := '[]'::jsonb;
begin
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if coalesce(cardinality(invitation_ids), 0) > 1000 then
    raise exception 'Resend at most 1000 invitations in one call' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  for v_id in select x from unnest(invitation_ids) with ordinality u(x, n) where x is not null group by x order by min(n) loop
    v_sent := v_sent || jsonb_build_array("better_supabase"."resend_invitation"(v_id, valid_for));
  end loop;
  return v_sent;
end;
$$;

-- A new email, role or prefill for an open invitation that has not expired;
-- null keeps the current value. The caller needs what invite_member needs, and may assign
-- both the current and the new role. The token and expiry stay, and another
-- open invitation for the new email is replaced. on_accept replaces the roles
-- or teams it names, with the checks invite_member makes. Returns the
-- invitation without its token.

create or replace function "better_supabase"."update_invitation" (
  invitation_id uuid,
  invitee_email text  default null,
  invitee_role  text  default null,
  prefill       jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  current_invite "large_app"."organization_invitations";
  updated "large_app"."organization_invitations";
  tenant uuid;
  platform_current "large_app"."organization_invitations";
  platform_updated "large_app"."organization_invitations";
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if invitee_email is not null and btrim(invitee_email) = '' then
    raise exception 'The email address is empty' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  select * into current_invite from "large_app"."organization_invitations" i
  where i."id" = invitation_id and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
  for update;
  if current_invite."id" is null then
    select * into platform_current from "large_app"."organization_invitations" i
    where i."id" = invitation_id and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null
    for update;
    if platform_current."id" is not null then
      -- A caller who can't read the platform invitation, as its select
      -- policy decides, gets the answer an id that doesn't exist gets.
      if not service and not (select "better_supabase"."platform_invitations_readable"()) then
        raise exception 'No open invitation %', invitation_id using errcode = 'P0002', hint = 'INVITATION_INVALID';
      end if;
      if platform_current."expires_at" < now() then
        raise exception 'The invitation has expired; resend it to renew it' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
      end if;
      if not service and not (select coalesce(better_supabase.is_platform('platform.invite'), false)) then
        raise exception 'Not allowed to invite platform users' using errcode = '42501', hint = 'INVITATION_FORBIDDEN';
      end if;
      if invitee_role is not null and (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
        raise exception 'Unknown platform role %', invitee_role using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
      end if;
      -- No platform role ceiling: holding the invite permission is enough.
      if invitee_email is not null then
        delete from "large_app"."organization_invitations" i
        where lower(i."email") = lower(btrim(invitee_email))
          and i."id" <> invitation_id and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null;
      end if;
      platform_updated := platform_current;
    if invitee_email is not null then
      platform_updated."email" := lower(btrim(invitee_email));
    end if;
    if invitee_role is not null then
      platform_updated."role_id" := (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1);
    end if;
    if prefill is not null then
      platform_updated."prefill" := prefill;
    end if;
    update "large_app"."organization_invitations" i
    set "email" = platform_updated."email",
      "role_id" = platform_updated."role_id",
      "prefill" = platform_updated."prefill"
    where i."id" = invitation_id
    returning * into platform_updated;
      perform "better_supabase".emit_event('invitation.updated', jsonb_build_object('invitationId', platform_updated."id", 'organizationId', null, 'email', platform_updated."email", 'role', platform_updated."role_id"), 'invitations/' || platform_updated."id"::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.updated',
    category => 'membership',
    target_type => 'invitation',
    record_id => platform_updated."id"::text,
    metadata => jsonb_build_object('invitationId', platform_updated."id", 'organizationId', null, 'email', platform_updated."email", 'role', platform_updated."role_id")
  );
      return (jsonb_build_object(
    'id', platform_updated."id",
    'tenant', null,
    'email', platform_updated."email",
    'role', platform_updated."role_id",
    'expires_at', platform_updated."expires_at",
    'created_at', platform_updated."created_at",
    'invited_by', platform_updated."invited_by",
    'organization', null,
    'prefill', platform_updated."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = platform_updated."invited_by"),
    'token', null
  ) || "better_supabase"."invitation_extra"(platform_updated."id")) - 'token';
    end if;
    raise exception 'No open invitation %', invitation_id using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  -- A caller who can't read the invitation, as its select policy decides,
  -- gets the answer an id that doesn't exist gets.
  if not service and not (current_invite."organization_id" in (select "better_supabase"."invitation_tenant_ids"())) then
    raise exception 'No open invitation %', invitation_id using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if current_invite."expires_at" < now() then
    raise exception 'The invitation has expired; resend it to renew it' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
  end if;
  tenant := current_invite."organization_id";
  if not service and not coalesce(better_supabase.member_can(auth.uid(), tenant, 'members.invite'), false) then
    raise exception 'Not allowed to invite members' using errcode = '42501', hint = 'INVITATION_FORBIDDEN';
  end if;
  if better_supabase.tenant_disabled(tenant) or not exists (select 1 from "large_app"."organizations" o where o."id" = tenant) then
    raise exception 'The organization is not active' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if invitee_role is not null and (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown role %', invitee_role using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  if not service and (
    not better_supabase.can_assign(tenant, (select r."key"::text from "large_app"."roles" r where r."id"::text = (current_invite."role_id")::text))
    or (invitee_role is not null and not better_supabase.can_assign(tenant, (select r."key"::text from "large_app"."roles" r where r."id"::text = (((select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1)))::text)))
  ) then
    raise exception 'That role is above your own' using errcode = '42501', hint = 'INVITATION_ROLE_FORBIDDEN';
  end if;
  if invitee_email is not null and exists (
    select 1 from "large_app"."organization_users" m join auth.users u on u.id = m."user_id"
    where m."organization_id" = tenant and lower(u.email) = lower(btrim(invitee_email))
  ) then
    raise exception '% is already a member', invitee_email using errcode = '23505', hint = 'INVITATION_ALREADY_MEMBER';
  end if;
  if invitee_email is not null then
    delete from "large_app"."organization_invitations" i
    where i."organization_id" = tenant
      and lower(i."email") = lower(btrim(invitee_email))
      and i."id" <> invitation_id
      and i."accepted_at" is null and i."declined_at" is null;
  end if;

  updated := current_invite;
    if invitee_email is not null then
      updated."email" := lower(btrim(invitee_email));
    end if;
    if invitee_role is not null then
      updated."role_id" := (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"large_app"."roles")."id"), false) desc limit 1);
    end if;
    if prefill is not null then
      updated."prefill" := prefill;
    end if;
    update "large_app"."organization_invitations" i
    set "email" = updated."email",
      "role_id" = updated."role_id",
      "prefill" = updated."prefill"
    where i."id" = invitation_id
    returning * into updated;
  perform "better_supabase".emit_event('invitation.updated', jsonb_build_object('invitationId', updated."id", 'organizationId', tenant::text, 'email', updated."email", 'role', updated."role_id"), 'invitations/' || updated."id"::text, (tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.updated',
    category => 'membership',
    target_type => 'invitation',
    record_id => updated."id"::text,
    tenant => (tenant)::uuid,
    metadata => jsonb_build_object('invitationId', updated."id", 'organizationId', tenant::text, 'email', updated."email", 'role', updated."role_id")
  );
  return (jsonb_build_object(
    'id', updated."id",
    'tenant', updated."organization_id",
    'email', updated."email",
    'role', updated."role_id",
    'expires_at', updated."expires_at",
    'created_at', updated."created_at",
    'invited_by', updated."invited_by",
    'organization', (select jsonb_build_object('id', o."id", 'name', o."name")
      from "large_app"."organizations" o where o."id" = updated."organization_id"),
    'prefill', updated."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = updated."invited_by"),
    'token', null
  ) || "better_supabase"."invitation_extra"(updated."id")) - 'token';
end;
$$;

-- Revokes an open invitation (deletes it when revokedAt is mapped to null).
create or replace function "better_supabase"."revoke_invitation" (
  invitation_id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  tenant text;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  delete from "large_app"."organization_invitations" i where i."id" = invitation_id and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.member_can(auth.uid(), i."organization_id", 'members.invite'), false)) and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
  returning i."organization_id"::text into tenant;
  if found then
    perform "better_supabase".emit_event('invitation.revoked', jsonb_build_object('invitationId', invitation_id, 'organizationId', tenant), 'invitations/' || invitation_id::text, (tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.revoked',
    category => 'membership',
    target_type => 'invitation',
    record_id => invitation_id::text,
    tenant => (tenant)::uuid,
    metadata => jsonb_build_object('invitationId', invitation_id, 'organizationId', tenant)
  );
    return true;
  end if;
  delete from "large_app"."organization_invitations" i where i."id" = invitation_id and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('platform.invite'), false))) and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null;
  if found then
    perform "better_supabase".emit_event('invitation.revoked', jsonb_build_object('invitationId', invitation_id, 'organizationId', null), 'invitations/' || invitation_id::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.revoked',
    category => 'membership',
    target_type => 'invitation',
    record_id => invitation_id::text,
    metadata => jsonb_build_object('invitationId', invitation_id, 'organizationId', null)
  );
    return true;
  end if;
  return false;
end;
$$;

-- The invitee declines with the token, signed in or not.
create or replace function "better_supabase"."decline_invitation" (
  token text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  declined_id uuid;
  tenant text;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  update "large_app"."organization_invitations" i set "declined_at" = now() where i."token" = token and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
  returning i."id", i."organization_id"::text into declined_id, tenant;
  if declined_id is not null then
    perform "better_supabase".emit_event('invitation.declined', jsonb_build_object('invitationId', declined_id, 'organizationId', tenant), 'invitations/' || declined_id::text, (tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.declined',
    category => 'membership',
    target_type => 'invitation',
    record_id => declined_id::text,
    tenant => (tenant)::uuid,
    metadata => jsonb_build_object('invitationId', declined_id, 'organizationId', tenant)
  );
    return true;
  end if;
  update "large_app"."organization_invitations" i set "declined_at" = now() where i."token" = token and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null
  returning i."id" into declined_id;
  if declined_id is not null then
    perform "better_supabase".emit_event('invitation.declined', jsonb_build_object('invitationId', declined_id, 'organizationId', null), 'invitations/' || declined_id::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.declined',
    category => 'membership',
    target_type => 'invitation',
    record_id => declined_id::text,
    metadata => jsonb_build_object('invitationId', declined_id, 'organizationId', null)
  );
    return true;
  end if;
  return false;
end;
$$;

create or replace function "better_supabase"."decline_invitation_by_id" (
  invitation_id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  declined_id uuid;
  tenant text;
  invitee_email text;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select lower(u.email) into invitee_email
  from auth.users u
  where u.id = auth.uid() and u.email_confirmed_at is not null;
  if invitee_email is null then
    return false;
  end if;
  update "large_app"."organization_invitations" i set "declined_at" = now() where i."id" = invitation_id and lower(i."email") = invitee_email and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
  returning i."id", i."organization_id"::text into declined_id, tenant;
  if declined_id is not null then
    perform "better_supabase".emit_event('invitation.declined', jsonb_build_object('invitationId', declined_id, 'organizationId', tenant), 'invitations/' || declined_id::text, (tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.declined',
    category => 'membership',
    target_type => 'invitation',
    record_id => declined_id::text,
    tenant => (tenant)::uuid,
    metadata => jsonb_build_object('invitationId', declined_id, 'organizationId', tenant)
  );
    return true;
  end if;
  update "large_app"."organization_invitations" i set "declined_at" = now() where i."id" = invitation_id and lower(i."email") = invitee_email and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null
  returning i."id" into declined_id;
  if declined_id is not null then
    perform "better_supabase".emit_event('invitation.declined', jsonb_build_object('invitationId', declined_id, 'organizationId', null), 'invitations/' || declined_id::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.declined',
    category => 'membership',
    target_type => 'invitation',
    record_id => declined_id::text,
    metadata => jsonb_build_object('invitationId', declined_id, 'organizationId', null)
  );
    return true;
  end if;
  return false;
end;
$$;

-- What an invitation link shows before sign-in: status (pending, accepted,
-- declined, revoked or expired), email, role, organization (id plus
-- blocks.invitations.options.previewColumns) and prefill. Null for an unknown token.
-- An invitation_preview_extra(invitation uuid) returns jsonb hook adds its
-- keys, such as a role's display name or branding from another table.
create or replace function "better_supabase"."invitation_preview" (
  token text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  preview jsonb;
  invitation uuid;
begin
  select jsonb_build_object(
    'status', case
    when i."accepted_at" is not null then 'accepted'
    when i."declined_at" is not null then 'declined'
    when i."expires_at" < now() then 'expired'
    else 'pending'
  end,
    'email', i."email",
    'role', i."role_id",
    'tenant', i."organization_id",
    'expires_at', i."expires_at",
    'organization', (select jsonb_build_object('id', o."id", 'name', o."name")
      from "large_app"."organizations" o where o."id" = i."organization_id"),
    'prefill', i."prefill"
  ), i."id"
  into preview, invitation
  from "large_app"."organization_invitations" i
  where i."token" = invitation_preview.token and i."organization_id" is not null;
  if preview is null then
    select jsonb_build_object(
    'status', case
    when i."accepted_at" is not null then 'accepted'
    when i."declined_at" is not null then 'declined'
    when i."expires_at" < now() then 'expired'
    else 'pending'
  end,
    'email', i."email",
    'role', i."role_id",
    'tenant', null,
    'expires_at', i."expires_at",
    'organization', null,
    'prefill', i."prefill"
  ), i."id"
    into preview, invitation
    from "large_app"."organization_invitations" i
    where i."token" = invitation_preview.token and i."organization_id" is null;
  end if;
  if preview is not null then
    preview := preview || "better_supabase"."invitation_extra"(invitation);
  end if;
  return preview;
end;
$$;

create or replace function "better_supabase"."accepting_invitation"()
  returns uuid
  language sql
  stable
  set search_path = ''
  as $$
  select nullif(current_setting('better_supabase.accepting_invitation', true), '')::uuid
$$;

-- Accepts with the token for the signed-in user, whose confirmed email must
-- match, and returns the tenant (null for a platform invitation).
create or replace function "better_supabase"."accept_invitation" (
  token text
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  me uuid := auth.uid();
  invite "large_app"."organization_invitations";
  pinvite "large_app"."organization_invitations";
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if me is null then
    raise exception 'Sign in to accept an invitation' using errcode = '42501', hint = 'INVITATION_SIGN_IN';
  end if;
  select * into invite
  from "large_app"."organization_invitations" i
  where i."token" = token and i."organization_id" is not null
  for update;
  if invite."id" is null then
  select * into pinvite
  from "large_app"."organization_invitations" i
  where i."token" = token and i."organization_id" is null
  for update;
  if pinvite."id" is not null then
  if not (pinvite."accepted_at" is null and pinvite."declined_at" is null) then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if pinvite."expires_at" < now() then
    raise exception 'The invitation has expired; ask for a new one' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
  end if;
  if lower(pinvite."email") <> lower(coalesce(auth.jwt() ->> 'email', '')) then
    raise exception 'The invitation is for another email address' using errcode = '42501', hint = 'INVITATION_EMAIL_MISMATCH';
  end if;
  -- The email claim alone does not prove the address: an unconfirmed sign-up carries it too.
  if not exists (
    select 1 from auth.users u
    where u.id = me and u.email_confirmed_at is not null and lower(u.email) = lower(pinvite."email")
  ) then
    raise exception 'Confirm your email address before accepting the invitation' using errcode = '42501', hint = 'INVITATION_EMAIL_UNCONFIRMED';
  end if;
  if pinvite."invited_by" = me then
    raise exception 'You cannot accept your own invitation' using errcode = '42501', hint = 'INVITATION_SELF';
  end if;
  if pinvite."invited_by" is not null and not (
    coalesce(better_supabase.platform_can(pinvite."invited_by", 'platform.invite'), false)
  ) then
    raise exception 'The person who invited you can no longer assign that role' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
  end if;
  if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (pinvite."role_id")::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown platform role %', pinvite."role_id" using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  perform set_config('better_supabase.accepting_invitation', pinvite."id"::text, true);
  insert into "large_app"."user_roles" ("user_id", "role_id")
  values (me, (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (pinvite."role_id")::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1))
  on conflict do nothing;
  perform set_config('better_supabase.accepting_invitation', '', true);
  update "large_app"."organization_invitations"
  set "accepted_at" = now()
  where "id" = pinvite."id";
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invitation_accept"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using pinvite."id", me;
    end if;
  end;
  perform "better_supabase".emit_event('invitation.accepted', jsonb_build_object('invitationId', pinvite."id", 'organizationId', null, 'email', pinvite."email", 'role', pinvite."role_id"), 'invitations/' || pinvite."id"::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.accepted',
    category => 'membership',
    target_type => 'invitation',
    record_id => pinvite."id"::text,
    metadata => jsonb_build_object('invitationId', pinvite."id", 'organizationId', null, 'email', pinvite."email", 'role', pinvite."role_id")
  );
  return null;
  end if;
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if not (invite."accepted_at" is null and invite."declined_at" is null) then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if invite."expires_at" < now() then
    raise exception 'The invitation has expired; ask for a new one' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
  end if;
  if lower(invite."email") <> lower(coalesce(auth.jwt() ->> 'email', '')) then
    raise exception 'The invitation is for another email address' using errcode = '42501', hint = 'INVITATION_EMAIL_MISMATCH';
  end if;
  -- The email claim alone does not prove the address: an unconfirmed sign-up carries it too.
  if not exists (
    select 1 from auth.users u
    where u.id = me and u.email_confirmed_at is not null and lower(u.email) = lower(invite."email")
  ) then
    raise exception 'Confirm your email address before accepting the invitation' using errcode = '42501', hint = 'INVITATION_EMAIL_UNCONFIRMED';
  end if;
  if invite."invited_by" = me then
    raise exception 'You cannot accept your own invitation' using errcode = '42501', hint = 'INVITATION_SELF';
  end if;
  if better_supabase.tenant_disabled(invite."organization_id") or not exists (select 1 from "large_app"."organizations" o where o."id" = invite."organization_id") then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if exists (select 1 from "large_app"."organization_users" m where m."organization_id" = invite."organization_id" and m."user_id" = me) then
    raise exception 'You are already a member' using errcode = '23505', hint = 'INVITATION_ALREADY_MEMBER';
  end if;
    if invite."invited_by" is not null
      and better_supabase.can_user(invite."invited_by", 'organization', invite."organization_id", 'members.invite') is false then
      raise exception 'The person who invited you can no longer invite members' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
    end if;
    if invite."invited_by" is not null
      and not better_supabase.can_assign_as(invite."invited_by", invite."organization_id", (select r."key"::text from "large_app"."roles" r where r."id"::text = (invite."role_id")::text)) then
      raise exception 'The person who invited you can no longer assign that role' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
    end if;
  if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (invite."role_id")::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown role %', invite."role_id" using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  perform set_config('better_supabase.accepting_invitation', invite."id"::text, true);
  insert into "large_app"."organization_users" ("organization_id", "user_id", "role_id")
  values (invite."organization_id", me, (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (invite."role_id")::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1));
  perform set_config('better_supabase.accepting_invitation', '', true);
  update "large_app"."organization_invitations"
  set "accepted_at" = now()
  where "id" = invite."id";
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invitation_accept"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using invite."id", me;
    end if;
  end;
  perform "better_supabase".emit_event('invitation.accepted', jsonb_build_object('invitationId', invite."id", 'organizationId', invite."organization_id"::text, 'email', invite."email", 'role', invite."role_id"), 'invitations/' || invite."id"::text, (invite."organization_id")::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.accepted',
    category => 'membership',
    target_type => 'invitation',
    record_id => invite."id"::text,
    tenant => (invite."organization_id")::uuid,
    metadata => jsonb_build_object('invitationId', invite."id", 'organizationId', invite."organization_id"::text, 'email', invite."email", 'role', invite."role_id")
  );
  perform "better_supabase".emit_event('organization.member_added', jsonb_build_object('organizationId', invite."organization_id"::text, 'userId', me, 'role', invite."role_id"), 'organizations/' || invite."organization_id"::text, (invite."organization_id")::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'organization.member_added',
    category => 'membership',
    target_type => 'user',
    record_id => me::text,
    tenant => (invite."organization_id")::uuid,
    metadata => jsonb_build_object('organizationId', invite."organization_id"::text, 'userId', me, 'role', invite."role_id")
  );
  return invite."organization_id";
end;
$$;

create or replace function "better_supabase"."accept_invitation_by_id" (
  invitation_id uuid
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  me uuid := auth.uid();
  invite "large_app"."organization_invitations";
  pinvite "large_app"."organization_invitations";
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if me is null then
    raise exception 'Sign in to accept an invitation' using errcode = '42501', hint = 'INVITATION_SIGN_IN';
  end if;
  select * into invite
  from "large_app"."organization_invitations" i
  where i."id" = invitation_id and i."organization_id" is not null
  for update;
  if invite."id" is null then
  select * into pinvite
  from "large_app"."organization_invitations" i
  where i."id" = invitation_id and i."organization_id" is null
  for update;
  if pinvite."id" is not null then
  if not (pinvite."accepted_at" is null and pinvite."declined_at" is null) then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if pinvite."expires_at" < now() then
    raise exception 'The invitation has expired; ask for a new one' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
  end if;
  if lower(pinvite."email") <> lower(coalesce(auth.jwt() ->> 'email', '')) then
    raise exception 'The invitation is for another email address' using errcode = '42501', hint = 'INVITATION_EMAIL_MISMATCH';
  end if;
  -- The email claim alone does not prove the address: an unconfirmed sign-up carries it too.
  if not exists (
    select 1 from auth.users u
    where u.id = me and u.email_confirmed_at is not null and lower(u.email) = lower(pinvite."email")
  ) then
    raise exception 'Confirm your email address before accepting the invitation' using errcode = '42501', hint = 'INVITATION_EMAIL_UNCONFIRMED';
  end if;
  if pinvite."invited_by" = me then
    raise exception 'You cannot accept your own invitation' using errcode = '42501', hint = 'INVITATION_SELF';
  end if;
  if pinvite."invited_by" is not null and not (
    coalesce(better_supabase.platform_can(pinvite."invited_by", 'platform.invite'), false)
  ) then
    raise exception 'The person who invited you can no longer assign that role' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
  end if;
  if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (pinvite."role_id")::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown platform role %', pinvite."role_id" using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  perform set_config('better_supabase.accepting_invitation', pinvite."id"::text, true);
  insert into "large_app"."user_roles" ("user_id", "role_id")
  values (me, (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (pinvite."role_id")::text) and (r.scope = 'system') order by coalesce(r."id" = better_supabase.try_column_type((pinvite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1))
  on conflict do nothing;
  perform set_config('better_supabase.accepting_invitation', '', true);
  update "large_app"."organization_invitations"
  set "accepted_at" = now()
  where "id" = pinvite."id";
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invitation_accept"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using pinvite."id", me;
    end if;
  end;
  perform "better_supabase".emit_event('invitation.accepted', jsonb_build_object('invitationId', pinvite."id", 'organizationId', null, 'email', pinvite."email", 'role', pinvite."role_id"), 'invitations/' || pinvite."id"::text, null, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.accepted',
    category => 'membership',
    target_type => 'invitation',
    record_id => pinvite."id"::text,
    metadata => jsonb_build_object('invitationId', pinvite."id", 'organizationId', null, 'email', pinvite."email", 'role', pinvite."role_id")
  );
  return null;
  end if;
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if not (invite."accepted_at" is null and invite."declined_at" is null) then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if invite."expires_at" < now() then
    raise exception 'The invitation has expired; ask for a new one' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';
  end if;
  if lower(invite."email") <> lower(coalesce(auth.jwt() ->> 'email', '')) then
    raise exception 'The invitation is for another email address' using errcode = '42501', hint = 'INVITATION_EMAIL_MISMATCH';
  end if;
  -- The email claim alone does not prove the address: an unconfirmed sign-up carries it too.
  if not exists (
    select 1 from auth.users u
    where u.id = me and u.email_confirmed_at is not null and lower(u.email) = lower(invite."email")
  ) then
    raise exception 'Confirm your email address before accepting the invitation' using errcode = '42501', hint = 'INVITATION_EMAIL_UNCONFIRMED';
  end if;
  if invite."invited_by" = me then
    raise exception 'You cannot accept your own invitation' using errcode = '42501', hint = 'INVITATION_SELF';
  end if;
  if better_supabase.tenant_disabled(invite."organization_id") or not exists (select 1 from "large_app"."organizations" o where o."id" = invite."organization_id") then
    raise exception 'The invitation is invalid or has expired' using errcode = 'P0002', hint = 'INVITATION_INVALID';
  end if;
  if exists (select 1 from "large_app"."organization_users" m where m."organization_id" = invite."organization_id" and m."user_id" = me) then
    raise exception 'You are already a member' using errcode = '23505', hint = 'INVITATION_ALREADY_MEMBER';
  end if;
    if invite."invited_by" is not null
      and better_supabase.can_user(invite."invited_by", 'organization', invite."organization_id", 'members.invite') is false then
      raise exception 'The person who invited you can no longer invite members' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
    end if;
    if invite."invited_by" is not null
      and not better_supabase.can_assign_as(invite."invited_by", invite."organization_id", (select r."key"::text from "large_app"."roles" r where r."id"::text = (invite."role_id")::text)) then
      raise exception 'The person who invited you can no longer assign that role' using errcode = '42501', hint = 'INVITATION_INVITER_REVOKED';
    end if;
  if (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (invite."role_id")::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1) is null then
    raise exception 'Unknown role %', invite."role_id" using errcode = '23514', hint = 'INVITATION_ROLE_UNKNOWN';
  end if;
  perform set_config('better_supabase.accepting_invitation', invite."id"::text, true);
  insert into "large_app"."organization_users" ("organization_id", "user_id", "role_id")
  values (invite."organization_id", me, (select r."id" from "large_app"."roles" r where (r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id") or r."key"::text = (invite."role_id")::text) and (r.scope = 'organization') order by coalesce(r."id" = better_supabase.try_column_type((invite."role_id")::text, (null::"large_app"."roles")."id"), false) desc limit 1));
  perform set_config('better_supabase.accepting_invitation', '', true);
  update "large_app"."organization_invitations"
  set "accepted_at" = now()
  where "id" = invite."id";
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invitation_accept"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using invite."id", me;
    end if;
  end;
  perform "better_supabase".emit_event('invitation.accepted', jsonb_build_object('invitationId', invite."id", 'organizationId', invite."organization_id"::text, 'email', invite."email", 'role', invite."role_id"), 'invitations/' || invite."id"::text, (invite."organization_id")::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'invitation.accepted',
    category => 'membership',
    target_type => 'invitation',
    record_id => invite."id"::text,
    tenant => (invite."organization_id")::uuid,
    metadata => jsonb_build_object('invitationId', invite."id", 'organizationId', invite."organization_id"::text, 'email', invite."email", 'role', invite."role_id")
  );
  perform "better_supabase".emit_event('organization.member_added', jsonb_build_object('organizationId', invite."organization_id"::text, 'userId', me, 'role', invite."role_id"), 'organizations/' || invite."organization_id"::text, (invite."organization_id")::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'organization.member_added',
    category => 'membership',
    target_type => 'user',
    record_id => me::text,
    tenant => (invite."organization_id")::uuid,
    metadata => jsonb_build_object('organizationId', invite."organization_id"::text, 'userId', me, 'role', invite."role_id")
  );
  return invite."organization_id";
end;
$$;

-- The caller's open invitations, for an in-app inbox: the invitation without
-- its token, its organization (id plus previewColumns) and the keys an
-- invitation_preview_extra(invitation uuid) hook adds.
create or replace function "better_supabase"."my_invitations"()
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  invitee_email text;
  result jsonb := '[]'::jsonb;
begin
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select lower(u.email) into invitee_email
  from auth.users u
  where u.id = auth.uid() and u.email_confirmed_at is not null;
  if invitee_email is null then
    return result;
  end if;
  select coalesce(jsonb_agg(x.invitation order by x.expires_at), '[]'::jsonb)
  into result
  from (
    select (jsonb_build_object(
    'id', i."id",
    'tenant', i."organization_id",
    'email', i."email",
    'role', i."role_id",
    'expires_at', i."expires_at",
    'created_at', i."created_at",
    'invited_by', i."invited_by",
    'organization', (select jsonb_build_object('id', o."id", 'name', o."name")
      from "large_app"."organizations" o where o."id" = i."organization_id"),
    'prefill', i."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = i."invited_by"),
    'token', null
  ) || "better_supabase"."invitation_extra"(i."id")) - 'token' as invitation, i."id" as id, i."expires_at" as expires_at
    from "large_app"."organization_invitations" i
    where lower(i."email") = invitee_email
      and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is not null
    union all
    select (jsonb_build_object(
    'id', i."id",
    'tenant', null,
    'email', i."email",
    'role', i."role_id",
    'expires_at', i."expires_at",
    'created_at', i."created_at",
    'invited_by', i."invited_by",
    'organization', null,
    'prefill', i."prefill",
    'inviter', (select jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")
      from "large_app"."profiles" pr where pr."user_id" = i."invited_by"),
    'token', null
  ) || "better_supabase"."invitation_extra"(i."id")) - 'token' as invitation, i."id" as id, i."expires_at" as expires_at
    from "large_app"."organization_invitations" i
    where lower(i."email") = invitee_email
      and i."expires_at" >= now() and i."accepted_at" is null and i."declined_at" is null and i."organization_id" is null
  ) x;
  return result;
end;
$$;

revoke execute
  on function "better_supabase"."invite_member"(uuid, text, text, interval, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."invite_member"(uuid, text, text, interval, jsonb)
  to authenticated, service_role;

revoke execute
  on function "better_supabase"."invite_within_seats"(uuid, text, text, interval)
  from public, anon;

grant execute
  on function "better_supabase"."invite_within_seats"(uuid, text, text, interval)
  to authenticated, service_role;

revoke execute
  on function "better_supabase"."create_invitation"(uuid, text, text, interval)
  from public, anon;

grant execute
  on function "better_supabase"."create_invitation"(uuid, text, text, interval)
  to authenticated, service_role;

revoke execute on function "better_supabase"."resend_invitation"(uuid, interval) from public, anon;

grant execute
  on function "better_supabase"."resend_invitation"(uuid, interval)
  to authenticated, service_role;

revoke execute
  on function "better_supabase"."resend_invitations"(uuid[], interval)
  from public, anon;

grant execute
  on function "better_supabase"."resend_invitations"(uuid[], interval)
  to authenticated, service_role;

revoke execute
  on function "better_supabase"."update_invitation"(uuid, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."update_invitation"(uuid, text, text, jsonb)
  to authenticated, service_role;

revoke execute on function "better_supabase"."revoke_invitation"(uuid) from public, anon;

grant execute on function "better_supabase"."revoke_invitation"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."decline_invitation"(text) from public;

grant execute
  on function "better_supabase"."decline_invitation"(text)
  to anon, authenticated, service_role;

revoke execute on function "better_supabase"."invitation_preview"(text) from public;

grant execute
  on function "better_supabase"."invitation_preview"(text)
  to anon, authenticated, service_role;

revoke execute on function "better_supabase"."accept_invitation"(text) from public, anon;

grant execute on function "better_supabase"."accept_invitation"(text) to authenticated;

revoke execute on function "better_supabase"."accept_invitation_by_id"(uuid) from public, anon;

grant execute on function "better_supabase"."accept_invitation_by_id"(uuid) to authenticated;

revoke execute on function "better_supabase"."decline_invitation_by_id"(uuid) from public, anon;

grant execute on function "better_supabase"."decline_invitation_by_id"(uuid) to authenticated;

revoke execute on function "better_supabase"."my_invitations"() from public, anon;

grant execute on function "better_supabase"."my_invitations"() to authenticated;

revoke execute on function "better_supabase"."accepting_invitation"() from public, anon;

grant execute on function "better_supabase"."accepting_invitation"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."organization_invitations"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("organization_id" = any(array(select "better_supabase"."invitation_tenant_ids"())) or (select
      "better_supabase"."platform_invitations_readable"()))
  );

create policy bsb_tenant_scope_insert on "large_app"."organization_invitations"
  as restrictive
  for insert
  to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."organization_invitations"
  as restrictive
  for update
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."organization_invitations"
  as restrictive
  for delete
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));

-- What invitations declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_invitations"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"invitations","level":3,"operations":{"invite":"members.invite","revoke":"members.invite","read":"members.invite","invitePlatform":"platform.invite"},"tables":[
  {"name":"large_app.organization_invitations","table":"\"large_app\".\"organization_invitations\"","tenant":"organization_id","restore":false,"omit":["token"]}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_invitations"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_invitations"() to service_role;
