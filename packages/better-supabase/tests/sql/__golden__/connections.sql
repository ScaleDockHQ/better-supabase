-- ==== alone: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:5626fcec2854ca03262e4a8f876386d467d2d124bfd9d1bb7db9187242a5a090
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table "better_supabase"."connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The member who connected their own account; null for a tenant-wide one.
  "user_id" uuid,
  "provider" text not null constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  "account_id" text not null constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320),
  "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200),
  "scopes" text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled')),
  "credential_ref" jsonb,
  -- When the access token expires.
  "expires_at" timestamptz,
  "refresh_claim" uuid,
  "refresh_lease_until" timestamptz,
  "last_refreshed_at" timestamptz,
  "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "provider", "account_id", "user_id")
);
create index "connections_user_idx" on "better_supabase"."connections" ("user_id") where "user_id" is not null;
create index "connections_expiry_idx" on "better_supabase"."connections" ("expires_at") where "status" = 'active';
alter table "better_supabase"."connections" enable row level security;
revoke all on "better_supabase"."connections" from public, anon, authenticated;
grant select on "better_supabase"."connections" to authenticated;
grant all on "better_supabase"."connections" to service_role;
create policy bsb_connections_read on "better_supabase"."connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table "better_supabase"."connection_syncs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500),
  -- The local record the resource syncs into, such as a calendar.
  "target_type" text,
  "target_id" text,
  "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000),
  "full_resync" boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled')),
  "claim" uuid,
  "lease_until" timestamptz,
  "last_run_at" timestamptz,
  "last_success_at" timestamptz,
  "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0),
  "next_attempt_at" timestamptz not null default now(),
  "disabled_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource")
);
create index "connection_syncs_due_idx" on "better_supabase"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index "connection_syncs_tenant_idx" on "better_supabase"."connection_syncs" ("tenant_id");
alter table "better_supabase"."connection_syncs" enable row level security;
revoke all on "better_supabase"."connection_syncs" from public, anon, authenticated;
grant select on "better_supabase"."connection_syncs" to authenticated;
grant all on "better_supabase"."connection_syncs" to service_role;
create policy bsb_connection_syncs_read on "better_supabase"."connection_syncs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table "better_supabase"."connection_mappings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null default '',
  "external_id" text not null constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024),
  "subject_type" text,
  "subject_id" text,
  "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024),
  "last_seen_at" timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource", "external_id"),
  constraint bsb_connection_mappings_check check (("subject_type" is null) = ("subject_id" is null))
);
create index "connection_mappings_subject_idx" on "better_supabase"."connection_mappings" ("tenant_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "better_supabase"."connection_mappings" enable row level security;
revoke all on "better_supabase"."connection_mappings" from public, anon, authenticated;
grant select on "better_supabase"."connection_mappings" to authenticated;
grant all on "better_supabase"."connection_mappings" to service_role;
create policy bsb_connection_mappings_read on "better_supabase"."connection_mappings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "better_supabase"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "better_supabase"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "better_supabase"."connections" y
    where y."tenant_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."connections" as x ("tenant_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("tenant_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "better_supabase"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "better_supabase"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "better_supabase"."connections" x where x."tenant_id" = list_connections.tenant
$$;
revoke execute on function "better_supabase"."list_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "better_supabase"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."connections" where "id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "better_supabase"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "better_supabase"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "better_supabase"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "better_supabase"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  update "better_supabase"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "better_supabase"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "better_supabase"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "better_supabase"."connection_syncs" ("tenant_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "better_supabase"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "better_supabase"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "better_supabase"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "better_supabase"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "better_supabase"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "better_supabase"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "better_supabase"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "better_supabase"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "better_supabase"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "better_supabase"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "better_supabase"."connection_syncs" y
    join "better_supabase"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "better_supabase"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "better_supabase"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "better_supabase"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "tenant_id" into v_tenant from "better_supabase"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "better_supabase"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "better_supabase"."connection_mappings" as x ("tenant_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "better_supabase"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "better_supabase"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_syncs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_syncs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_syncs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_syncs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_mappings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_mappings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_mappings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_mappings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "connection_mappings_tenant_idx" on "better_supabase"."connection_mappings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:875149bdecb4ea5aa06636c5347dd9e394faa2da73b275285a3eb6946efb622c
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table "better_supabase"."connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The member who connected their own account; null for a tenant-wide one.
  "user_id" uuid,
  "provider" text not null constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  "account_id" text not null constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320),
  "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200),
  "scopes" text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled')),
  "credential_ref" jsonb,
  -- When the access token expires.
  "expires_at" timestamptz,
  "refresh_claim" uuid,
  "refresh_lease_until" timestamptz,
  "last_refreshed_at" timestamptz,
  "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "provider", "account_id", "user_id")
);
create index "connections_user_idx" on "better_supabase"."connections" ("user_id") where "user_id" is not null;
create index "connections_expiry_idx" on "better_supabase"."connections" ("expires_at") where "status" = 'active';
alter table "better_supabase"."connections" enable row level security;
revoke all on "better_supabase"."connections" from public, anon, authenticated;
grant select on "better_supabase"."connections" to authenticated;
grant all on "better_supabase"."connections" to service_role;
create policy bsb_connections_read on "better_supabase"."connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table "better_supabase"."connection_syncs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500),
  -- The local record the resource syncs into, such as a calendar.
  "target_type" text,
  "target_id" text,
  "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000),
  "full_resync" boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled')),
  "claim" uuid,
  "lease_until" timestamptz,
  "last_run_at" timestamptz,
  "last_success_at" timestamptz,
  "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0),
  "next_attempt_at" timestamptz not null default now(),
  "disabled_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource")
);
create index "connection_syncs_due_idx" on "better_supabase"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index "connection_syncs_tenant_idx" on "better_supabase"."connection_syncs" ("tenant_id");
alter table "better_supabase"."connection_syncs" enable row level security;
revoke all on "better_supabase"."connection_syncs" from public, anon, authenticated;
grant select on "better_supabase"."connection_syncs" to authenticated;
grant all on "better_supabase"."connection_syncs" to service_role;
create policy bsb_connection_syncs_read on "better_supabase"."connection_syncs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table "better_supabase"."connection_mappings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null default '',
  "external_id" text not null constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024),
  "subject_type" text,
  "subject_id" text,
  "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024),
  "last_seen_at" timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource", "external_id"),
  constraint bsb_connection_mappings_check check (("subject_type" is null) = ("subject_id" is null))
);
create index "connection_mappings_subject_idx" on "better_supabase"."connection_mappings" ("tenant_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "better_supabase"."connection_mappings" enable row level security;
revoke all on "better_supabase"."connection_mappings" from public, anon, authenticated;
grant select on "better_supabase"."connection_mappings" to authenticated;
grant all on "better_supabase"."connection_mappings" to service_role;
create policy bsb_connection_mappings_read on "better_supabase"."connection_mappings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "better_supabase"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "better_supabase"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "better_supabase"."connections" y
    where y."tenant_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."connections" as x ("tenant_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("tenant_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    perform "better_supabase".emit_event('connection.created', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status"), 'connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/connections');
  perform better_supabase.audit_event(
    event_type => 'connection.created',
    category => 'integration',
    target_type => 'connection',
    record_id => v_row."id"::text,
    target_label => v_row."provider" || ':' || v_row."account_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status")
  );
  else
    perform "better_supabase".emit_event('connection.updated', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status"), 'connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/connections');
  perform better_supabase.audit_event(
    event_type => 'connection.updated',
    category => 'integration',
    target_type => 'connection',
    record_id => v_row."id"::text,
    target_label => v_row."provider" || ':' || v_row."account_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "better_supabase"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "better_supabase"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "better_supabase"."connections" x where x."tenant_id" = list_connections.tenant
$$;
revoke execute on function "better_supabase"."list_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "better_supabase"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."connections" where "id" = v_row."id";
  perform "better_supabase".emit_event('connection.deleted', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status"), 'connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/connections');
  perform better_supabase.audit_event(
    event_type => 'connection.deleted',
    category => 'integration',
    target_type => 'connection',
    record_id => v_row."id"::text,
    target_label => v_row."provider" || ':' || v_row."account_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "better_supabase"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "better_supabase"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "better_supabase"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "better_supabase"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  update "better_supabase"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    perform "better_supabase".emit_event('connection.updated', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status"), 'connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/connections');
  perform better_supabase.audit_event(
    event_type => 'connection.updated',
    category => 'integration',
    target_type => 'connection',
    record_id => v_row."id"::text,
    target_label => v_row."provider" || ':' || v_row."account_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'connectionId', v_row."id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'userId', v_row."user_id", 'status', v_row."status")
  );
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "better_supabase"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "better_supabase"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "better_supabase"."connection_syncs" ("tenant_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "better_supabase"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "better_supabase"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "better_supabase"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "better_supabase"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "better_supabase"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "better_supabase"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "better_supabase"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "better_supabase"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "better_supabase"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "better_supabase"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "better_supabase"."connection_syncs" y
    join "better_supabase"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "better_supabase"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "better_supabase"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "better_supabase"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "tenant_id" into v_tenant from "better_supabase"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "better_supabase"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "better_supabase"."connection_mappings" as x ("tenant_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "better_supabase"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "better_supabase"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_syncs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_syncs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_syncs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_syncs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_mappings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_mappings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_mappings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_mappings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "connection_mappings_tenant_idx" on "better_supabase"."connection_mappings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"},"tables":[
  {"name":"better_supabase.connections","table":"\"better_supabase\".\"connections\"","user":"user_id","tenant":"tenant_id","omit":["refresh_claim","credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.connection_syncs","table":"\"better_supabase\".\"connection_syncs\"","tenant":"tenant_id","omit":["claim"]},
  {"name":"better_supabase.connection_mappings","table":"\"better_supabase\".\"connection_mappings\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.connections deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"connection","event_prefix":"connection"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:8f5ed5ac3a4231f7bc18dc2e4b2e102418c75b59fdda6247f96108c7d344bf73
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table "app_private"."connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The member who connected their own account; null for a tenant-wide one.
  "user_id" uuid,
  "provider" text not null constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  "account_id" text not null constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320),
  "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200),
  "scopes" text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled')),
  "credential_ref" jsonb,
  -- When the access token expires.
  "expires_at" timestamptz,
  "refresh_claim" uuid,
  "refresh_lease_until" timestamptz,
  "last_refreshed_at" timestamptz,
  "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "provider", "account_id", "user_id")
);
create index "connections_user_idx" on "app_private"."connections" ("user_id") where "user_id" is not null;
create index "connections_expiry_idx" on "app_private"."connections" ("expires_at") where "status" = 'active';
alter table "app_private"."connections" enable row level security;
revoke all on "app_private"."connections" from public, anon, authenticated;
grant select on "app_private"."connections" to authenticated;
grant all on "app_private"."connections" to service_role;
create policy bsb_connections_read on "app_private"."connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table "app_private"."connection_syncs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."connections" ("id") on delete cascade,
  "resource" text not null constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500),
  -- The local record the resource syncs into, such as a calendar.
  "target_type" text,
  "target_id" text,
  "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000),
  "full_resync" boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled')),
  "claim" uuid,
  "lease_until" timestamptz,
  "last_run_at" timestamptz,
  "last_success_at" timestamptz,
  "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0),
  "next_attempt_at" timestamptz not null default now(),
  "disabled_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource")
);
create index "connection_syncs_due_idx" on "app_private"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index "connection_syncs_tenant_idx" on "app_private"."connection_syncs" ("tenant_id");
alter table "app_private"."connection_syncs" enable row level security;
revoke all on "app_private"."connection_syncs" from public, anon, authenticated;
grant select on "app_private"."connection_syncs" to authenticated;
grant all on "app_private"."connection_syncs" to service_role;
create policy bsb_connection_syncs_read on "app_private"."connection_syncs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "app_private"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table "app_private"."connection_mappings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."connections" ("id") on delete cascade,
  "resource" text not null default '',
  "external_id" text not null constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024),
  "subject_type" text,
  "subject_id" text,
  "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024),
  "last_seen_at" timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource", "external_id"),
  constraint bsb_connection_mappings_check check (("subject_type" is null) = ("subject_id" is null))
);
create index "connection_mappings_subject_idx" on "app_private"."connection_mappings" ("tenant_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "app_private"."connection_mappings" enable row level security;
revoke all on "app_private"."connection_mappings" from public, anon, authenticated;
grant select on "app_private"."connection_mappings" to authenticated;
grant all on "app_private"."connection_mappings" to service_role;
create policy bsb_connection_mappings_read on "app_private"."connection_mappings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "app_private"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "app_private"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "app_private"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "app_private"."connections" y
    where y."tenant_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "app_private"."connections" as x ("tenant_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("tenant_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "app_private"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "app_private"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "app_private"."get_connection"(uuid) from public, anon;
grant execute on function "app_private"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "app_private"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "app_private"."connections" x where x."tenant_id" = list_connections.tenant
$$;
revoke execute on function "app_private"."list_connections"(uuid) from public, anon;
grant execute on function "app_private"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "app_private"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "app_private"."connections" where "id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."delete_connection"(uuid) from public, anon;
grant execute on function "app_private"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "app_private"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "app_private"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "app_private"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "app_private"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "app_private"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "app_private"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "app_private"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."connections"%rowtype;
begin
  update "app_private"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "app_private"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "app_private"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "app_private"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "app_private"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "app_private"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "app_private"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "tenant_id" into v_tenant from "app_private"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "app_private"."connection_syncs" ("tenant_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "app_private"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "app_private"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "app_private"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "app_private"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "app_private"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "app_private"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "app_private"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "app_private"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "app_private"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "app_private"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "app_private"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "app_private"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "app_private"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "app_private"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "app_private"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "app_private"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "app_private"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "app_private"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "app_private"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "app_private"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "app_private"."connection_syncs" y
    join "app_private"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "app_private"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "app_private"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "app_private"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "app_private"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "app_private"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "app_private"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "tenant_id" into v_tenant from "app_private"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "app_private"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "app_private"."connection_mappings" as x ("tenant_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "app_private"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "app_private"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "app_private"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "app_private"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "app_private"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "app_private"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "app_private"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "app_private"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "app_private"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."connection_syncs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "app_private"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "app_private"."connection_syncs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."connection_syncs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."connection_syncs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."connection_mappings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "app_private"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "app_private"."connection_mappings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."connection_mappings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."connection_mappings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "connection_mappings_tenant_idx" on "app_private"."connection_mappings" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:610f8ff9f3a48f9bef1102d9fc09a9d65d041eca0433e7a1c1b7c9b65304df52
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table "better_supabase"."connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The member who connected their own account; null for a tenant-wide one.
  "user_id" uuid,
  "provider" text not null constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  "account_id" text not null constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320),
  "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200),
  "scopes" text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled')),
  "credential_ref" jsonb,
  -- When the access token expires.
  "expires_at" timestamptz,
  "refresh_claim" uuid,
  "refresh_lease_until" timestamptz,
  "last_refreshed_at" timestamptz,
  "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "provider", "account_id", "user_id")
);
create index "connections_user_idx" on "better_supabase"."connections" ("user_id") where "user_id" is not null;
create index "connections_expiry_idx" on "better_supabase"."connections" ("expires_at") where "status" = 'active';
alter table "better_supabase"."connections" enable row level security;
revoke all on "better_supabase"."connections" from public, anon, authenticated;
grant select on "better_supabase"."connections" to authenticated;
grant all on "better_supabase"."connections" to service_role;
create policy bsb_connections_read on "better_supabase"."connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table "better_supabase"."connection_syncs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500),
  -- The local record the resource syncs into, such as a calendar.
  "target_type" text,
  "target_id" text,
  "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000),
  "full_resync" boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled')),
  "claim" uuid,
  "lease_until" timestamptz,
  "last_run_at" timestamptz,
  "last_success_at" timestamptz,
  "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0),
  "next_attempt_at" timestamptz not null default now(),
  "disabled_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource")
);
create index "connection_syncs_due_idx" on "better_supabase"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index "connection_syncs_tenant_idx" on "better_supabase"."connection_syncs" ("tenant_id");
alter table "better_supabase"."connection_syncs" enable row level security;
revoke all on "better_supabase"."connection_syncs" from public, anon, authenticated;
grant select on "better_supabase"."connection_syncs" to authenticated;
grant all on "better_supabase"."connection_syncs" to service_role;
create policy bsb_connection_syncs_read on "better_supabase"."connection_syncs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table "better_supabase"."connection_mappings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null default '',
  "external_id" text not null constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024),
  "subject_type" text,
  "subject_id" text,
  "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024),
  "last_seen_at" timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource", "external_id"),
  constraint bsb_connection_mappings_check check (("subject_type" is null) = ("subject_id" is null))
);
create index "connection_mappings_subject_idx" on "better_supabase"."connection_mappings" ("tenant_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "better_supabase"."connection_mappings" enable row level security;
revoke all on "better_supabase"."connection_mappings" from public, anon, authenticated;
grant select on "better_supabase"."connection_mappings" to authenticated;
grant all on "better_supabase"."connection_mappings" to service_role;
create policy bsb_connection_mappings_read on "better_supabase"."connection_mappings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "better_supabase"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "better_supabase"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "better_supabase"."connections" y
    where y."tenant_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."connections" as x ("tenant_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("tenant_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "better_supabase"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "better_supabase"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "better_supabase"."connections" x where x."tenant_id" = list_connections.tenant
$$;
revoke execute on function "better_supabase"."list_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "better_supabase"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."connections" where "id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "better_supabase"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "better_supabase"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "better_supabase"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "better_supabase"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  update "better_supabase"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "better_supabase"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "better_supabase"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "better_supabase"."connection_syncs" ("tenant_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "better_supabase"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "better_supabase"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "better_supabase"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "better_supabase"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "better_supabase"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "better_supabase"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "better_supabase"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "better_supabase"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "better_supabase"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "better_supabase"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "better_supabase"."connection_syncs" y
    join "better_supabase"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "better_supabase"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "better_supabase"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "better_supabase"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "tenant_id" into v_tenant from "better_supabase"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "better_supabase"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "better_supabase"."connection_mappings" as x ("tenant_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "better_supabase"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "better_supabase"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_syncs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_syncs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_syncs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_syncs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_mappings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_mappings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_mappings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_mappings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "connection_mappings_tenant_idx" on "better_supabase"."connection_mappings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- blocks.connections.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_connection"($1, $2, $3, $4) $$;
revoke execute on function "api"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_connection"(uuid, text, text, jsonb) to service_role;

create or replace function "api"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_connection"($1) $$;
revoke execute on function "api"."get_connection"(uuid) from public, anon;
grant execute on function "api"."get_connection"(uuid) to authenticated, service_role;

create or replace function "api"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_connections"($1) $$;
revoke execute on function "api"."list_connections"(uuid) from public, anon;
grant execute on function "api"."list_connections"(uuid) to authenticated, service_role;

create or replace function "api"."delete_connection"(connection_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_connection"($1) $$;
revoke execute on function "api"."delete_connection"(uuid) from public, anon;
grant execute on function "api"."delete_connection"(uuid) to authenticated, service_role;

create or replace function "api"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_connection_refresh"($1, $2) $$;
revoke execute on function "api"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."claim_connection_refresh"(uuid, integer) to service_role;

create or replace function "api"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_connection_refresh"($1, $2, $3, $4) $$;
revoke execute on function "api"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "api"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

create or replace function "api"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_connection_refresh"($1, $2, $3, $4) $$;
revoke execute on function "api"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "api"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

create or replace function "api"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."due_connection_refreshes"($1, $2) $$;
revoke execute on function "api"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "api"."due_connection_refreshes"(integer, integer) to service_role;

create or replace function "api"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_connection_sync"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "api"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

create or replace function "api"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_connection_sync"($1, $2, $3, $4) $$;
revoke execute on function "api"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "api"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

create or replace function "api"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_connection_sync"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "api"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

create or replace function "api"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reset_connection_sync"($1, $2) $$;
revoke execute on function "api"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "api"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_connection_syncs"($1) $$;
revoke execute on function "api"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "api"."list_connection_syncs"(uuid) to authenticated, service_role;

create or replace function "api"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."due_connection_syncs"($1) $$;
revoke execute on function "api"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "api"."due_connection_syncs"(integer) to service_role;

create or replace function "api"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."changed_connection_mappings"($1, $2, $3) $$;
revoke execute on function "api"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

create or replace function "api"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_connection_mappings"($1, $2, $3) $$;
revoke execute on function "api"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

create or replace function "api"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."find_connection_mappings"($1, $2, $3) $$;
revoke execute on function "api"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "api"."find_connection_mappings"(uuid, text, text[]) to service_role;

create or replace function "api"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."stale_connection_mappings"($1, $2, $3) $$;
revoke execute on function "api"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "api"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:e965bfa03ff7f6bc79211a3e0cbe4e2486d05fb2399d4af5263fe0b390437f8f
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
-- better_supabase.connections is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."connections" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."connections" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."connections" add column if not exists "user_id" uuid;
alter table "better_supabase"."connections" add column if not exists "provider" text constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$');
alter table "better_supabase"."connections" add column if not exists "account_id" text constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320);
alter table "better_supabase"."connections" add column if not exists "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200);
alter table "better_supabase"."connections" add column if not exists "scopes" text[] not null default '{}';
alter table "better_supabase"."connections" add column if not exists "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled'));
alter table "better_supabase"."connections" add column if not exists "credential_ref" jsonb;
alter table "better_supabase"."connections" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."connections" add column if not exists "refresh_claim" uuid;
alter table "better_supabase"."connections" add column if not exists "refresh_lease_until" timestamptz;
alter table "better_supabase"."connections" add column if not exists "last_refreshed_at" timestamptz;
alter table "better_supabase"."connections" add column if not exists "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000);
alter table "better_supabase"."connections" add column if not exists "last_error_at" timestamptz;
alter table "better_supabase"."connections" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."connections" add column if not exists "created_by" uuid;
alter table "better_supabase"."connections" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."connections" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "connections_id_idx" on "better_supabase"."connections" ("id");
create index if not exists "connections_user_idx" on "better_supabase"."connections" ("user_id") where "user_id" is not null;
create index if not exists "connections_expiry_idx" on "better_supabase"."connections" ("expires_at") where "status" = 'active';
alter table "better_supabase"."connections" enable row level security;
grant select on "better_supabase"."connections" to authenticated;
grant all on "better_supabase"."connections" to service_role;
create policy bsb_connections_select on "better_supabase"."connections"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('connections.read')) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
-- better_supabase.connection_syncs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."connection_syncs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."connection_syncs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."connection_syncs" add column if not exists "connection_id" uuid references "better_supabase"."connections" ("id") on delete cascade;
alter table "better_supabase"."connection_syncs" add column if not exists "resource" text constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500);
alter table "better_supabase"."connection_syncs" add column if not exists "target_type" text;
alter table "better_supabase"."connection_syncs" add column if not exists "target_id" text;
alter table "better_supabase"."connection_syncs" add column if not exists "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000);
alter table "better_supabase"."connection_syncs" add column if not exists "full_resync" boolean not null default true;
alter table "better_supabase"."connection_syncs" add column if not exists "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled'));
alter table "better_supabase"."connection_syncs" add column if not exists "claim" uuid;
alter table "better_supabase"."connection_syncs" add column if not exists "lease_until" timestamptz;
alter table "better_supabase"."connection_syncs" add column if not exists "last_run_at" timestamptz;
alter table "better_supabase"."connection_syncs" add column if not exists "last_success_at" timestamptz;
alter table "better_supabase"."connection_syncs" add column if not exists "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000);
alter table "better_supabase"."connection_syncs" add column if not exists "last_error_at" timestamptz;
alter table "better_supabase"."connection_syncs" add column if not exists "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0);
alter table "better_supabase"."connection_syncs" add column if not exists "next_attempt_at" timestamptz not null default now();
alter table "better_supabase"."connection_syncs" add column if not exists "disabled_at" timestamptz;
alter table "better_supabase"."connection_syncs" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."connection_syncs" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "connection_syncs_id_idx" on "better_supabase"."connection_syncs" ("id");
create index if not exists "connection_syncs_connection_id_idx" on "better_supabase"."connection_syncs" ("connection_id");
create index if not exists "connection_syncs_due_idx" on "better_supabase"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index if not exists "connection_syncs_tenant_idx" on "better_supabase"."connection_syncs" ("tenant_id");
alter table "better_supabase"."connection_syncs" enable row level security;
grant select on "better_supabase"."connection_syncs" to authenticated;
grant all on "better_supabase"."connection_syncs" to service_role;
create policy bsb_connection_syncs_select on "better_supabase"."connection_syncs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
-- better_supabase.connection_mappings is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."connection_mappings" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."connection_mappings" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."connection_mappings" add column if not exists "connection_id" uuid references "better_supabase"."connections" ("id") on delete cascade;
alter table "better_supabase"."connection_mappings" add column if not exists "resource" text not null default '';
alter table "better_supabase"."connection_mappings" add column if not exists "external_id" text constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024);
alter table "better_supabase"."connection_mappings" add column if not exists "subject_type" text;
alter table "better_supabase"."connection_mappings" add column if not exists "subject_id" text;
alter table "better_supabase"."connection_mappings" add column if not exists "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024);
alter table "better_supabase"."connection_mappings" add column if not exists "last_seen_at" timestamptz not null default now();
alter table "better_supabase"."connection_mappings" add column if not exists "removed_at" timestamptz;
alter table "better_supabase"."connection_mappings" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."connection_mappings" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "connection_mappings_id_idx" on "better_supabase"."connection_mappings" ("id");
create index if not exists "connection_mappings_connection_id_idx" on "better_supabase"."connection_mappings" ("connection_id");
create index if not exists "connection_mappings_subject_idx" on "better_supabase"."connection_mappings" ("tenant_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "better_supabase"."connection_mappings" enable row level security;
grant select on "better_supabase"."connection_mappings" to authenticated;
grant all on "better_supabase"."connection_mappings" to service_role;
create policy bsb_connection_mappings_select on "better_supabase"."connection_mappings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "better_supabase"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "better_supabase"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "better_supabase"."connections" y
    where y."tenant_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."connections" as x ("tenant_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("tenant_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "better_supabase"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "better_supabase"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "better_supabase"."connections" x where x."tenant_id" = list_connections.tenant
$$;
revoke execute on function "better_supabase"."list_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "better_supabase"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."connections" where "id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "better_supabase"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "better_supabase"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "better_supabase"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "better_supabase"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  update "better_supabase"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "better_supabase"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "better_supabase"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "better_supabase"."connection_syncs" ("tenant_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "better_supabase"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "better_supabase"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "better_supabase"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "better_supabase"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "better_supabase"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "better_supabase"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "better_supabase"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "better_supabase"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "better_supabase"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "better_supabase"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "better_supabase"."connection_syncs" y
    join "better_supabase"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "better_supabase"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "better_supabase"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "better_supabase"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "tenant_id" into v_tenant from "better_supabase"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "better_supabase"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "better_supabase"."connection_mappings" as x ("tenant_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "better_supabase"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "better_supabase"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."connections" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('connections.read')) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connections" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."connections" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."connections" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."connection_syncs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_syncs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_syncs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_syncs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_mappings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_mappings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_mappings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_mappings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "connection_mappings_tenant_idx" on "better_supabase"."connection_mappings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block connections@1 managed
-- @bsb-hash sha256:fb4e5ffbfd8e30bd02db8edf1fe5ded41538db316d792cb4b83ae4139b8fa242
-- Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.

-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table "better_supabase"."connections" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  -- The member who connected their own account; null for a tenant-wide one.
  "user_id" uuid,
  "provider" text not null constraint bsb_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  "account_id" text not null constraint bsb_connections_account_id_check check (length("account_id") >= 1 and length("account_id") <= 320),
  "label" text constraint bsb_connections_label_check check ("label" is null or length("label") <= 200),
  "scopes" text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  "status" text not null default 'active' constraint bsb_connections_status_check check ("status" in ('active', 'reauthorize', 'disabled')),
  "credential_ref" jsonb,
  -- When the access token expires.
  "expires_at" timestamptz,
  "refresh_claim" uuid,
  "refresh_lease_until" timestamptz,
  "last_refreshed_at" timestamptz,
  "last_error" text constraint bsb_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("org_id", "provider", "account_id", "user_id")
);
create index "connections_user_idx" on "better_supabase"."connections" ("user_id") where "user_id" is not null;
create index "connections_expiry_idx" on "better_supabase"."connections" ("expires_at") where "status" = 'active';
alter table "better_supabase"."connections" enable row level security;
revoke all on "better_supabase"."connections" from public, anon, authenticated;
grant select on "better_supabase"."connections" to authenticated;
grant all on "better_supabase"."connections" to service_role;
create policy bsb_connections_read on "better_supabase"."connections"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()));

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table "better_supabase"."connection_syncs" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null constraint bsb_connection_syncs_resource_check check (length("resource") >= 1 and length("resource") <= 500),
  -- The local record the resource syncs into, such as a calendar.
  "target_type" text,
  "target_id" text,
  "cursor" text constraint bsb_connection_syncs_cursor_check check ("cursor" is null or length("cursor") <= 4000),
  "full_resync" boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  "status" text not null default 'idle' constraint bsb_connection_syncs_status_check check ("status" in ('idle', 'failing', 'disabled')),
  "claim" uuid,
  "lease_until" timestamptz,
  "last_run_at" timestamptz,
  "last_success_at" timestamptz,
  "last_error" text constraint bsb_connection_syncs_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_at" timestamptz,
  "failures" integer not null default 0 constraint bsb_connection_syncs_failures_check check ("failures" >= 0),
  "next_attempt_at" timestamptz not null default now(),
  "disabled_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource")
);
create index "connection_syncs_due_idx" on "better_supabase"."connection_syncs" ("next_attempt_at") where "status" <> 'disabled';
create index "connection_syncs_tenant_idx" on "better_supabase"."connection_syncs" ("org_id");
alter table "better_supabase"."connection_syncs" enable row level security;
revoke all on "better_supabase"."connection_syncs" from public, anon, authenticated;
grant select on "better_supabase"."connection_syncs" to authenticated;
grant all on "better_supabase"."connection_syncs" to service_role;
create policy bsb_connection_syncs_read on "better_supabase"."connection_syncs"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table "better_supabase"."connection_mappings" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."connections" ("id") on delete cascade,
  "resource" text not null default '',
  "external_id" text not null constraint bsb_connection_mappings_external_id_check check (length("external_id") >= 1 and length("external_id") <= 1024),
  "subject_type" text,
  "subject_id" text,
  "etag" text constraint bsb_connection_mappings_etag_check check ("etag" is null or length("etag") <= 1024),
  "last_seen_at" timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "resource", "external_id"),
  constraint bsb_connection_mappings_check check (("subject_type" is null) = ("subject_id" is null))
);
create index "connection_mappings_subject_idx" on "better_supabase"."connection_mappings" ("org_id", "subject_type", "subject_id") where "subject_id" is not null;
alter table "better_supabase"."connection_mappings" enable row level security;
revoke all on "better_supabase"."connection_mappings" from public, anon, authenticated;
grant select on "better_supabase"."connection_mappings" to authenticated;
grant all on "better_supabase"."connection_mappings" to service_role;
create policy bsb_connection_mappings_read on "better_supabase"."connection_mappings"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())));

-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function "better_supabase"."upsert_connection"(tenant uuid, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row "better_supabase"."connections"%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    raise exception 'status must be active, reauthorize or disabled' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    raise exception 'credentialRef must be an object' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  select y."updated_at" into v_seen from "better_supabase"."connections" y
    where y."org_id" = upsert_connection.tenant and y."provider" = upsert_connection.provider
      and y."account_id" = upsert_connection.account_id and y."user_id" is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."connections" as x ("org_id", "user_id", "provider", "account_id", "label", "scopes", "status", "credential_ref", "expires_at", "metadata", "created_by")
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict ("org_id", "provider", "account_id", "user_id") do update set
    "label" = case when v_item ? 'label' then excluded."label" else x."label" end,
    "scopes" = case when v_item ? 'scopes' then excluded."scopes" else x."scopes" end,
    "status" = case when v_item ? 'status' then excluded."status" else x."status" end,
    "credential_ref" = case when v_item ? 'credentialRef' then excluded."credential_ref" else x."credential_ref" end,
    "expires_at" = case when v_item ? 'tokenExpiresAt' then excluded."expires_at" else x."expires_at" end,
    "metadata" = case when v_item ? 'metadata' then excluded."metadata" else x."metadata" end,
    "last_error" = case when coalesce(excluded."status", 'active') = 'active' and v_item ? 'credentialRef' then null else x."last_error" end,
    "updated_at" = now()
  returning x.* into v_row;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection"(uuid, text, text, jsonb) to service_role;

-- One connection the caller can see, or null.
create or replace function "better_supabase"."get_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."connections" x where x."id" = get_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_connection"(uuid) to authenticated, service_role;

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function "better_supabase"."list_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."provider", x."account_id", x."id"), '[]'::jsonb)
  from "better_supabase"."connections" x where x."org_id" = list_connections.tenant
$$;
revoke execute on function "better_supabase"."list_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connections"(uuid) to authenticated, service_role;

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function "better_supabase"."delete_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."connections" where "id" = delete_connection.connection_id;
  if not found then
    return null;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_row."org_id", 'connections.manage'), false) or coalesce(v_row."user_id" = (select auth.uid()), false)) then
    if not (coalesce(better_supabase.can('tenant', v_row."org_id", 'connections.read'), false)) then
      return null;
    end if;
    raise exception 'not allowed to disconnect this account' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."connections" where "id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_connection"(uuid) to authenticated, service_role;

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function "better_supabase"."claim_connection_refresh"(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    raise exception 'lease_seconds must be between 1 and 3600' using errcode = '22023', hint = 'CONNECTION_INVALID';
  end if;
  update "better_supabase"."connections" x set
    "refresh_claim" = gen_random_uuid(),
    "refresh_lease_until" = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x."id" = claim_connection_refresh.connection_id
    and x."status" = 'active'
    and (x."refresh_lease_until" is null or x."refresh_lease_until" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'provider', v_row."provider", 'accountId', v_row."account_id", 'label', v_row."label", 'scopes', to_jsonb(v_row."scopes"), 'status', v_row."status", 'credentialRef', v_row."credential_ref", 'tokenExpiresAt', v_row."expires_at", 'lastRefreshedAt', v_row."last_refreshed_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('claim', v_row."refresh_claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_refresh"(uuid, integer) to service_role;

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function "better_supabase"."complete_connection_refresh"(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connections" x set
    "expires_at" = complete_connection_refresh.expires_at,
    "credential_ref" = coalesce(complete_connection_refresh.credential_ref, x."credential_ref"),
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_refreshed_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "updated_at" = now()
  where x."id" = complete_connection_refresh.connection_id and x."refresh_claim" = complete_connection_refresh.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_refresh"(uuid, uuid, timestamptz, jsonb) to service_role;

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function "better_supabase"."fail_connection_refresh"(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connections"%rowtype;
begin
  update "better_supabase"."connections" x set
    "refresh_claim" = null,
    "refresh_lease_until" = null,
    "last_error" = left(fail_connection_refresh.error, 2000),
    "last_error_at" = now(),
    "status" = case when fail_connection_refresh.reauthorize then 'reauthorize' else x."status" end,
    "updated_at" = now()
  where x."id" = fail_connection_refresh.connection_id and x."refresh_claim" = fail_connection_refresh.claim
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if fail_connection_refresh.reauthorize then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_refresh"(uuid, uuid, text, boolean) to service_role;

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function "better_supabase"."due_connection_refreshes"(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'provider', x."provider", 'accountId', x."account_id", 'label', x."label", 'scopes', to_jsonb(x."scopes"), 'status', x."status", 'credentialRef', x."credential_ref", 'tokenExpiresAt', x."expires_at", 'lastRefreshedAt', x."last_refreshed_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."connections" y
    where y."status" = 'active'
      and y."expires_at" <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y."refresh_lease_until" is null or y."refresh_lease_until" <= now())
    order by y."expires_at"
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_refreshes"(integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_refreshes"(integer, integer) to service_role;

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function "better_supabase"."claim_connection_sync"(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    raise exception 'lease_seconds must be between 1 and 86400' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  select "org_id" into v_tenant from "better_supabase"."connections"
    where "id" = claim_connection_sync.connection_id and "status" = 'active';
  if not found then
    return null;
  end if;
  insert into "better_supabase"."connection_syncs" ("org_id", "connection_id", "resource", "target_type", "target_id")
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict ("connection_id", "resource") do nothing;
  update "better_supabase"."connection_syncs" x set
    "claim" = gen_random_uuid(),
    "lease_until" = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    "last_run_at" = now(),
    "target_type" = coalesce(claim_connection_sync.target_type, x."target_type"),
    "target_id" = coalesce(claim_connection_sync.target_id, x."target_id"),
    "updated_at" = now()
  where x."connection_id" = claim_connection_sync.connection_id
    and x."resource" = claim_connection_sync.resource
    and x."status" <> 'disabled'
    and (x."lease_until" is null or x."lease_until" <= now())
    and (claim_connection_sync.force or x."next_attempt_at" <= now())
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'resource', v_row."resource", 'targetType', v_row."target_type", 'targetId', v_row."target_id", 'cursor', v_row."cursor", 'fullResync', v_row."full_resync", 'status', v_row."status", 'lastRunAt', v_row."last_run_at", 'lastSuccessAt', v_row."last_success_at", 'lastError', v_row."last_error", 'lastErrorAt', v_row."last_error_at", 'failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabledAt', v_row."disabled_at") || jsonb_build_object('claim', v_row."claim");
end;
$$;
revoke execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_connection_sync"(uuid, text, text, text, integer, boolean) to service_role;

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function "better_supabase"."complete_connection_sync"(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."connection_syncs" x set
    "cursor" = complete_connection_sync.cursor,
    "full_resync" = false,
    "status" = 'idle',
    "claim" = null,
    "lease_until" = null,
    "last_success_at" = now(),
    "last_error" = null,
    "last_error_at" = null,
    "failures" = 0,
    "next_attempt_at" = coalesce(complete_connection_sync.next_at, now()),
    "updated_at" = now()
  where x."id" = complete_connection_sync.sync_id and x."claim" = complete_connection_sync.claim;
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_connection_sync"(uuid, uuid, text, timestamptz) to service_role;

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function "better_supabase"."fail_connection_sync"(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."connection_syncs"%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    raise exception 'max_failures must be at least 1 and the backoff seconds at least 0' using errcode = '22023', hint = 'CONNECTION_SYNC_INVALID';
  end if;
  update "better_supabase"."connection_syncs" x set
    "failures" = x."failures" + 1,
    "status" = case when x."failures" + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    "disabled_at" = case when x."failures" + 1 >= fail_connection_sync.max_failures then now() else null end,
    "cursor" = case when fail_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(fail_connection_sync.full_resync, false),
    "claim" = null,
    "lease_until" = null,
    "last_error" = left(fail_connection_sync.error, 2000),
    "last_error_at" = now(),
    "next_attempt_at" = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x."failures", 30)))),
    "updated_at" = now()
  where x."id" = fail_connection_sync.sync_id and x."claim" = fail_connection_sync.claim
  returning x.* into v_row;
  if not found then
    return null;
  end if;
  return jsonb_build_object('failures', v_row."failures", 'nextAttemptAt', v_row."next_attempt_at", 'disabled', v_row."status" = 'disabled');
end;
$$;
revoke execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_connection_sync"(uuid, uuid, text, boolean, integer, integer, integer) to service_role;

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function "better_supabase"."reset_connection_sync"(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "org_id" into v_tenant from "better_supabase"."connection_syncs" where "id" = reset_connection_sync.sync_id;
  if not found or not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    return false;
  end if;
  if not (coalesce(better_supabase.can('tenant', v_tenant, 'connections.manage'), false)) then
    raise exception 'not allowed to reset this sync' using errcode = '42501', hint = 'CONNECTION_FORBIDDEN';
  end if;
  update "better_supabase"."connection_syncs" x set
    "status" = 'idle',
    "failures" = 0,
    "disabled_at" = null,
    "next_attempt_at" = now(),
    "cursor" = case when reset_connection_sync.full_resync then null else x."cursor" end,
    "full_resync" = x."full_resync" or coalesce(reset_connection_sync.full_resync, false),
    "updated_at" = now()
  where x."id" = reset_connection_sync.sync_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."reset_connection_sync"(uuid, boolean) to authenticated, service_role;

-- The sync state of a connection's resources the caller can see.
create or replace function "better_supabase"."list_connection_syncs"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") order by x."resource"), '[]'::jsonb)
  from "better_supabase"."connection_syncs" x where x."connection_id" = list_connection_syncs.connection_id
$$;
revoke execute on function "better_supabase"."list_connection_syncs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_connection_syncs"(uuid) to authenticated, service_role;

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function "better_supabase"."due_connection_syncs"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'connectionId', x."connection_id", 'resource', x."resource", 'targetType', x."target_type", 'targetId', x."target_id", 'cursor', x."cursor", 'fullResync', x."full_resync", 'status', x."status", 'lastRunAt', x."last_run_at", 'lastSuccessAt', x."last_success_at", 'lastError', x."last_error", 'lastErrorAt', x."last_error_at", 'failures', x."failures", 'nextAttemptAt', x."next_attempt_at", 'disabledAt', x."disabled_at") || jsonb_build_object('provider', x.provider) order by x."next_attempt_at"), '[]'::jsonb)
  from (
    select y.*, k."provider" as provider from "better_supabase"."connection_syncs" y
    join "better_supabase"."connections" k on k."id" = y."connection_id" and k."status" = 'active'
    where y."status" <> 'disabled'
      and y."next_attempt_at" <= now()
      and (y."lease_until" is null or y."lease_until" <= now())
    order by y."next_attempt_at"
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."due_connection_syncs"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_connection_syncs"(integer) to service_role;

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function "better_supabase"."changed_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'removedAt', x."removed_at") order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join "better_supabase"."connection_mappings" x
    on x."connection_id" = changed_connection_mappings.connection_id
    and x."resource" = coalesce(changed_connection_mappings.resource, '')
    and x."external_id" = i.external_id
  where x."id" is null or x."subject_id" is null or x."removed_at" is not null
    or x."etag" is distinct from i.etag
$$;
revoke execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."changed_connection_mappings"(uuid, text, jsonb) to service_role;

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function "better_supabase"."upsert_connection_mappings"(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_changed jsonb;
begin
  select "org_id" into v_tenant from "better_supabase"."connections" where "id" = upsert_connection_mappings.connection_id;
  if not found then
    raise exception 'connection not found' using errcode = 'P0002', hint = 'CONNECTION_NOT_FOUND';
  end if;
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x."external_id" as external_id, x."etag" as etag, x."subject_type" as subject_type,
      x."subject_id" as subject_id, x."removed_at" as removed_at
    from "better_supabase"."connection_mappings" x join input i on i.external_id = x."external_id"
    where x."connection_id" = upsert_connection_mappings.connection_id
      and x."resource" = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into "better_supabase"."connection_mappings" as x ("org_id", "connection_id", "resource", "external_id", "subject_type", "subject_id", "etag", "last_seen_at", "removed_at")
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict ("connection_id", "resource", "external_id") do update set
      "subject_type" = coalesce(excluded."subject_type", x."subject_type"),
      "subject_id" = coalesce(excluded."subject_id", x."subject_id"),
      "etag" = excluded."etag",
      "last_seen_at" = now(),
      "removed_at" = case when excluded."removed_at" is null then null else coalesce(x."removed_at", excluded."removed_at") end,
      "updated_at" = now()
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('externalId', w."external_id", 'subjectType', w."subject_type", 'subjectId', w."subject_id", 'etag', w."etag", 'lastSeenAt', w."last_seen_at", 'removedAt', w."removed_at") || jsonb_build_object('created', p.external_id is null, 'deleted', w."removed_at" is not null) order by w."external_id"), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w."external_id"
  where p.external_id is null
    or p.etag is distinct from w."etag"
    or p.subject_id is distinct from w."subject_id"
    or p.subject_type is distinct from w."subject_type"
    or (p.removed_at is null) <> (w."removed_at" is null);
  return v_changed;
end;
$$;
revoke execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_connection_mappings"(uuid, text, jsonb) to service_role;

-- The mappings of the given external ids, deleted ones included.
create or replace function "better_supabase"."find_connection_mappings"(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$$;
revoke execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."find_connection_mappings"(uuid, text, text[]) to service_role;

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function "better_supabase"."stale_connection_mappings"(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$$;
revoke execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."stale_connection_mappings"(uuid, text, timestamptz) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."connections" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connections" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connections" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connections" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_syncs" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_syncs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_syncs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_syncs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."connection_mappings" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('connections.read'))) or exists (select 1 from "better_supabase"."connections" own where own."id" = "connection_id" and own."user_id" = (select auth.uid())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."connection_mappings" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."connection_mappings" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."connection_mappings" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "connection_mappings_tenant_idx" on "better_supabase"."connection_mappings" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_syncs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."connection_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What connections declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_connections"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_connections"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_connections"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_208_connections.sql
-- better-supabase module: connections
-- @bsb-block-data connections
-- @bsb-hash sha256:74030b9728a8aec5da1b49b1e4fb795625995025bdb886095acc6cb7124bff19
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('connections', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
