-- ==== alone: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:f21c3cb85322ca33462024eaaffbeef2c051f9f447922413fe1ba08ef935abcf
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table "better_supabase"."sync_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100),
  "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled')),
  "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object'),
  "scopes" text[] not null default '{}',
  "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384),
  "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object'),
  "terms_accepted_at" timestamptz,
  "terms_accepted_by" uuid references auth.users (id) on delete set null,
  "blocked_until" timestamptz,
  "last_synced_at" timestamptz,
  "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "provider", "name")
);
create index sync_connections_created_by_idx on "better_supabase"."sync_connections" ("created_by") where "created_by" is not null;
create index sync_connections_terms_by_idx on "better_supabase"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "better_supabase"."sync_connections" enable row level security;
revoke all on "better_supabase"."sync_connections" from public, anon, authenticated;
grant select on "better_supabase"."sync_connections" to authenticated;
grant all on "better_supabase"."sync_connections" to service_role;
create policy bsb_sync_connections_read on "better_supabase"."sync_connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table "better_supabase"."sync_id_maps" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "remote_id" text not null constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200),
  "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200),
  "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200),
  "synced_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id"),
  unique ("connection_id", "entity", "remote_id")
);
create index sync_id_maps_tenant_idx on "better_supabase"."sync_id_maps" ("tenant_id", "connection_id");
alter table "better_supabase"."sync_id_maps" enable row level security;
revoke all on "better_supabase"."sync_id_maps" from public, anon, authenticated;
grant select on "better_supabase"."sync_id_maps" to authenticated;
grant all on "better_supabase"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_read on "better_supabase"."sync_id_maps"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table "better_supabase"."sync_states" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull')),
  "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped')),
  "payload_hash" text not null constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200),
  "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1),
  "next_attempt_at" timestamptz not null default now(),
  "claim" uuid,
  "lease_expires_at" timestamptz,
  "remote_id" text,
  "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100),
  "synced_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id", "direction")
);
create index sync_states_due_idx on "better_supabase"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index sync_states_tenant_idx on "better_supabase"."sync_states" ("tenant_id", "status", "updated_at" desc);
alter table "better_supabase"."sync_states" enable row level security;
revoke all on "better_supabase"."sync_states" from public, anon, authenticated;
grant select on "better_supabase"."sync_states" to authenticated;
grant all on "better_supabase"."sync_states" to service_role;
create policy bsb_sync_states_read on "better_supabase"."sync_states"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
create table "better_supabase"."sync_connection_cursors" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "stream" text not null constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "cursor" jsonb not null,
  "updated_at" timestamptz not null default now(),
  primary key ("connection_id", "stream")
);
create index sync_connection_cursors_tenant_idx on "better_supabase"."sync_connection_cursors" ("tenant_id");
alter table "better_supabase"."sync_connection_cursors" enable row level security;
revoke all on "better_supabase"."sync_connection_cursors" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table "better_supabase"."sync_connection_webhook_keys" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "dedupe_key" text not null constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300),
  "received_at" timestamptz not null default now(),
  primary key ("connection_id", "dedupe_key")
);
create index sync_connection_webhook_keys_tenant_idx on "better_supabase"."sync_connection_webhook_keys" ("tenant_id");
create index sync_connection_webhook_keys_received_idx on "better_supabase"."sync_connection_webhook_keys" ("received_at");
alter table "better_supabase"."sync_connection_webhook_keys" enable row level security;
revoke all on "better_supabase"."sync_connection_webhook_keys" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_webhook_keys" to service_role;
create or replace function "better_supabase"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_connections"
    where "tenant_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "better_supabase"."sync_connections" ("tenant_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "better_supabase"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "better_supabase"."sync_connections" where "id" = v_id;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "better_supabase"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "better_supabase"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  null;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "better_supabase"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connections" where "id" = v_conn."id";
  null;
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "better_supabase"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "better_supabase"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "better_supabase"."sync_connections" x where x."tenant_id" = list_sync_connections.tenant
$$;
revoke execute on function "better_supabase"."list_sync_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "better_supabase"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "better_supabase"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "better_supabase"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = request_sync.connection_id and "tenant_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "better_supabase"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "better_supabase"."sync_states" ("tenant_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "better_supabase"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "better_supabase"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "better_supabase"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."tenant_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "better_supabase"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."tenant_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "better_supabase"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "better_supabase"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "better_supabase"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_conn "better_supabase"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "better_supabase"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "better_supabase"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'conflict' then
    update "better_supabase"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  else
    update "better_supabase"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "better_supabase"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "better_supabase"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "better_supabase"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    null;
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "better_supabase"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "better_supabase"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "better_supabase"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."sync_states" x
    where x."tenant_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "better_supabase"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "better_supabase"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."tenant_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "better_supabase"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "better_supabase"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "better_supabase"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "better_supabase"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "better_supabase"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "better_supabase"."sync_connection_cursors" ("tenant_id", "connection_id", "stream", "cursor")
  values (v_conn."tenant_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "better_supabase"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "better_supabase"."sync_connection_webhook_keys" ("tenant_id", "connection_id", "dedupe_key") values (v_conn."tenant_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "better_supabase"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "better_supabase"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."tenant_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "better_supabase"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "better_supabase"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sync_connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_id_maps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_id_maps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_id_maps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_id_maps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_states" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_states" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_states" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_states" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:7956431e1d572c5459ad981ddf294cadb72409384939c19535349b0592fe6c8e
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table "better_supabase"."sync_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100),
  "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled')),
  "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object'),
  "scopes" text[] not null default '{}',
  "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384),
  "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object'),
  "terms_accepted_at" timestamptz,
  "terms_accepted_by" uuid references auth.users (id) on delete set null,
  "blocked_until" timestamptz,
  "last_synced_at" timestamptz,
  "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "provider", "name")
);
create index sync_connections_created_by_idx on "better_supabase"."sync_connections" ("created_by") where "created_by" is not null;
create index sync_connections_terms_by_idx on "better_supabase"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "better_supabase"."sync_connections" enable row level security;
revoke all on "better_supabase"."sync_connections" from public, anon, authenticated;
grant select on "better_supabase"."sync_connections" to authenticated;
grant all on "better_supabase"."sync_connections" to service_role;
create policy bsb_sync_connections_read on "better_supabase"."sync_connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table "better_supabase"."sync_id_maps" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "remote_id" text not null constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200),
  "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200),
  "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200),
  "synced_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id"),
  unique ("connection_id", "entity", "remote_id")
);
create index sync_id_maps_tenant_idx on "better_supabase"."sync_id_maps" ("tenant_id", "connection_id");
alter table "better_supabase"."sync_id_maps" enable row level security;
revoke all on "better_supabase"."sync_id_maps" from public, anon, authenticated;
grant select on "better_supabase"."sync_id_maps" to authenticated;
grant all on "better_supabase"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_read on "better_supabase"."sync_id_maps"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table "better_supabase"."sync_states" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull')),
  "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped')),
  "payload_hash" text not null constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200),
  "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1),
  "next_attempt_at" timestamptz not null default now(),
  "claim" uuid,
  "lease_expires_at" timestamptz,
  "remote_id" text,
  "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100),
  "synced_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id", "direction")
);
create index sync_states_due_idx on "better_supabase"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index sync_states_tenant_idx on "better_supabase"."sync_states" ("tenant_id", "status", "updated_at" desc);
alter table "better_supabase"."sync_states" enable row level security;
revoke all on "better_supabase"."sync_states" from public, anon, authenticated;
grant select on "better_supabase"."sync_states" to authenticated;
grant all on "better_supabase"."sync_states" to service_role;
create policy bsb_sync_states_read on "better_supabase"."sync_states"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
create table "better_supabase"."sync_connection_cursors" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "stream" text not null constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "cursor" jsonb not null,
  "updated_at" timestamptz not null default now(),
  primary key ("connection_id", "stream")
);
create index sync_connection_cursors_tenant_idx on "better_supabase"."sync_connection_cursors" ("tenant_id");
alter table "better_supabase"."sync_connection_cursors" enable row level security;
revoke all on "better_supabase"."sync_connection_cursors" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table "better_supabase"."sync_connection_webhook_keys" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "dedupe_key" text not null constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300),
  "received_at" timestamptz not null default now(),
  primary key ("connection_id", "dedupe_key")
);
create index sync_connection_webhook_keys_tenant_idx on "better_supabase"."sync_connection_webhook_keys" ("tenant_id");
create index sync_connection_webhook_keys_received_idx on "better_supabase"."sync_connection_webhook_keys" ("received_at");
alter table "better_supabase"."sync_connection_webhook_keys" enable row level security;
revoke all on "better_supabase"."sync_connection_webhook_keys" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_webhook_keys" to service_role;
create or replace function "better_supabase"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_connections"
    where "tenant_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "better_supabase"."sync_connections" ("tenant_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "better_supabase"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "better_supabase"."sync_connections" where "id" = v_id;
  if v_inserted then
    perform "better_supabase".emit_event('sync_connection.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status"), 'sync-connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.created',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status")
  );
  else
    perform "better_supabase".emit_event('sync_connection.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status"), 'sync-connections/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.updated',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "better_supabase"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "better_supabase"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  perform "better_supabase".emit_event('sync_connection.updated', jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status"), 'sync-connections/' || v_conn."id"::text, (v_conn."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.updated',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_conn."id"::text,
    target_label => v_conn."name",
    tenant => (v_conn."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status")
  );
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "better_supabase"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connections" where "id" = v_conn."id";
  perform "better_supabase".emit_event('sync_connection.deleted', jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider"), 'sync-connections/' || v_conn."id"::text, (v_conn."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.deleted',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_conn."id"::text,
    target_label => v_conn."name",
    tenant => (v_conn."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider")
  );
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "better_supabase"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "better_supabase"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "better_supabase"."sync_connections" x where x."tenant_id" = list_sync_connections.tenant
$$;
revoke execute on function "better_supabase"."list_sync_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "better_supabase"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "better_supabase"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "better_supabase"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = request_sync.connection_id and "tenant_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "better_supabase"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "better_supabase"."sync_states" ("tenant_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    perform "better_supabase"."enqueue_job"(queue => 'sync', payload => jsonb_build_object('connectionId', v_conn."id"), dedupe_key => 'sync:' || v_conn."id"::text, dedupe_running => false);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "better_supabase"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "better_supabase"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "better_supabase"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."tenant_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "better_supabase"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."tenant_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "better_supabase"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "better_supabase"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    perform "better_supabase".emit_event('sync_state.synced', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id"), 'sync-states/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sync');
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "better_supabase"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_conn "better_supabase"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "better_supabase"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "better_supabase"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    perform "better_supabase".emit_event('sync_connection.updated', jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status"), 'sync-connections/' || v_conn."id"::text, (v_conn."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.updated',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_conn."id"::text,
    target_label => v_conn."name",
    tenant => (v_conn."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status")
  );
  elsif fail_sync_state.kind = 'conflict' then
    update "better_supabase"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    perform "better_supabase".emit_event('sync_state.conflicted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'code', v_row."last_error_code", 'error', v_row."last_error"), 'sync-states/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sync');
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    perform "better_supabase".emit_event('sync_state.failed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'code', v_row."last_error_code", 'error', v_row."last_error"), 'sync-states/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sync');
  else
    update "better_supabase"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "better_supabase"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    perform "better_supabase"."enqueue_job"(queue => 'sync', payload => jsonb_build_object('connectionId', v_row."connection_id"), delay => v_delay, dedupe_key => 'sync:' || v_row."connection_id"::text, dedupe_running => false);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "better_supabase"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "better_supabase"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    perform "better_supabase".emit_event('sync_connection.updated', jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status"), 'sync-connections/' || v_conn."id"::text, (v_conn."tenant_id")::text, null, 'better-supabase/sync');
  perform better_supabase.audit_event(
    event_type => 'sync_connection.updated',
    category => 'integration',
    target_type => 'sync_connection',
    record_id => v_conn."id"::text,
    target_label => v_conn."name",
    tenant => (v_conn."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_conn."tenant_id", 'id', v_conn."id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status")
  );
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "better_supabase"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "better_supabase"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    perform "better_supabase"."enqueue_job"(queue => 'sync', payload => jsonb_build_object('connectionId', v_row."connection_id"), dedupe_key => 'sync:' || v_row."connection_id"::text, dedupe_running => false);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "better_supabase"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."sync_states" x
    where x."tenant_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "better_supabase"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "better_supabase"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."tenant_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "better_supabase"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "better_supabase"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "better_supabase"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "better_supabase"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "better_supabase"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "better_supabase"."sync_connection_cursors" ("tenant_id", "connection_id", "stream", "cursor")
  values (v_conn."tenant_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "better_supabase"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "better_supabase"."sync_connection_webhook_keys" ("tenant_id", "connection_id", "dedupe_key") values (v_conn."tenant_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "better_supabase"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "better_supabase"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."tenant_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "better_supabase"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "better_supabase"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sync_connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_id_maps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_id_maps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_id_maps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_id_maps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_states" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_states" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_states" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_states" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"},"tables":[
  {"name":"better_supabase.sync_connections","table":"\"better_supabase\".\"sync_connections\"","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.sync_id_maps","table":"\"better_supabase\".\"sync_id_maps\"","tenant":"tenant_id"},
  {"name":"better_supabase.sync_states","table":"\"better_supabase\".\"sync_states\"","tenant":"tenant_id","omit":["claim"]},
  {"name":"better_supabase.sync_connection_cursors","table":"\"better_supabase\".\"sync_connection_cursors\"","tenant":"tenant_id"},
  {"name":"better_supabase.sync_connection_webhook_keys","table":"\"better_supabase\".\"sync_connection_webhook_keys\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sync_connections deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sync_connection","event_prefix":"sync_connection"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sync_id_maps deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sync_id_map","event_prefix":"sync_id_map"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sync_states deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sync_state","event_prefix":"sync_state"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:a7b1e733d48fe323a0c9ba4fc3d937e5278db09959fe0c38be497543b8381374
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table "app_private"."sync_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100),
  "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled')),
  "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object'),
  "scopes" text[] not null default '{}',
  "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384),
  "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object'),
  "terms_accepted_at" timestamptz,
  "terms_accepted_by" uuid references auth.users (id) on delete set null,
  "blocked_until" timestamptz,
  "last_synced_at" timestamptz,
  "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "provider", "name")
);
create index sync_connections_created_by_idx on "app_private"."sync_connections" ("created_by") where "created_by" is not null;
create index sync_connections_terms_by_idx on "app_private"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "app_private"."sync_connections" enable row level security;
revoke all on "app_private"."sync_connections" from public, anon, authenticated;
grant select on "app_private"."sync_connections" to authenticated;
grant all on "app_private"."sync_connections" to service_role;
create policy bsb_sync_connections_read on "app_private"."sync_connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table "app_private"."sync_id_maps" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "remote_id" text not null constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200),
  "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200),
  "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200),
  "synced_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id"),
  unique ("connection_id", "entity", "remote_id")
);
create index sync_id_maps_tenant_idx on "app_private"."sync_id_maps" ("tenant_id", "connection_id");
alter table "app_private"."sync_id_maps" enable row level security;
revoke all on "app_private"."sync_id_maps" from public, anon, authenticated;
grant select on "app_private"."sync_id_maps" to authenticated;
grant all on "app_private"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_read on "app_private"."sync_id_maps"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table "app_private"."sync_states" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull')),
  "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped')),
  "payload_hash" text not null constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200),
  "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1),
  "next_attempt_at" timestamptz not null default now(),
  "claim" uuid,
  "lease_expires_at" timestamptz,
  "remote_id" text,
  "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100),
  "synced_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id", "direction")
);
create index sync_states_due_idx on "app_private"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index sync_states_tenant_idx on "app_private"."sync_states" ("tenant_id", "status", "updated_at" desc);
alter table "app_private"."sync_states" enable row level security;
revoke all on "app_private"."sync_states" from public, anon, authenticated;
grant select on "app_private"."sync_states" to authenticated;
grant all on "app_private"."sync_states" to service_role;
create policy bsb_sync_states_read on "app_private"."sync_states"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
create table "app_private"."sync_connection_cursors" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."sync_connections" ("id") on delete cascade,
  "stream" text not null constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "cursor" jsonb not null,
  "updated_at" timestamptz not null default now(),
  primary key ("connection_id", "stream")
);
create index sync_connection_cursors_tenant_idx on "app_private"."sync_connection_cursors" ("tenant_id");
alter table "app_private"."sync_connection_cursors" enable row level security;
revoke all on "app_private"."sync_connection_cursors" from public, anon, authenticated;
grant all on "app_private"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table "app_private"."sync_connection_webhook_keys" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "app_private"."sync_connections" ("id") on delete cascade,
  "dedupe_key" text not null constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300),
  "received_at" timestamptz not null default now(),
  primary key ("connection_id", "dedupe_key")
);
create index sync_connection_webhook_keys_tenant_idx on "app_private"."sync_connection_webhook_keys" ("tenant_id");
create index sync_connection_webhook_keys_received_idx on "app_private"."sync_connection_webhook_keys" ("received_at");
alter table "app_private"."sync_connection_webhook_keys" enable row level security;
revoke all on "app_private"."sync_connection_webhook_keys" from public, anon, authenticated;
grant all on "app_private"."sync_connection_webhook_keys" to service_role;
create or replace function "app_private"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "app_private"."sync_connections"
    where "tenant_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "app_private"."sync_connections" ("tenant_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "app_private"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "app_private"."sync_connections" where "id" = v_id;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "app_private"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "app_private"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "app_private"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "app_private"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "app_private"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  null;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "app_private"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "app_private"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "app_private"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "app_private"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "app_private"."sync_connections" where "id" = v_conn."id";
  null;
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "app_private"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "app_private"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "app_private"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "app_private"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "app_private"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "app_private"."get_sync_connection"(uuid) from public, anon;
grant execute on function "app_private"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "app_private"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "app_private"."sync_connections" x where x."tenant_id" = list_sync_connections.tenant
$$;
revoke execute on function "app_private"."list_sync_connections"(uuid) from public, anon;
grant execute on function "app_private"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "app_private"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "app_private"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "app_private"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
  v_row "app_private"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = request_sync.connection_id and "tenant_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "app_private"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "app_private"."sync_states" ("tenant_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "app_private"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "app_private"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "app_private"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "app_private"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "app_private"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "app_private"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "app_private"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "app_private"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."tenant_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "app_private"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "app_private"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "app_private"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "app_private"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "app_private"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "app_private"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."tenant_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "app_private"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "app_private"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "app_private"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sync_states";
  v_conn "app_private"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "app_private"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "app_private"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "app_private"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'conflict' then
    update "app_private"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "app_private"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  else
    update "app_private"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "app_private"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "app_private"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "app_private"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "app_private"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    null;
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "app_private"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "app_private"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "app_private"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "app_private"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "app_private"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "app_private"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "app_private"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "app_private"."sync_states" x
    where x."tenant_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "app_private"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "app_private"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "app_private"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "app_private"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "app_private"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
  v_row "app_private"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "app_private"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "app_private"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."tenant_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "app_private"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "app_private"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "app_private"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "app_private"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "app_private"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "app_private"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "app_private"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "app_private"."sync_connection_cursors" ("tenant_id", "connection_id", "stream", "cursor")
  values (v_conn."tenant_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "app_private"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "app_private"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "app_private"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "app_private"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "app_private"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "app_private"."sync_connection_webhook_keys" ("tenant_id", "connection_id", "dedupe_key") values (v_conn."tenant_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "app_private"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "app_private"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."tenant_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "app_private"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "app_private"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "app_private"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "app_private"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."sync_connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."sync_connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sync_connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sync_connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."sync_id_maps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."sync_id_maps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sync_id_maps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sync_id_maps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."sync_states" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."sync_states" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sync_states" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sync_states" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:6c70aa0ddbcb3a8862c7504d56e14ba268dc03a82614fe8a3038099f716b0f12
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table "better_supabase"."sync_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100),
  "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled')),
  "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object'),
  "scopes" text[] not null default '{}',
  "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384),
  "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object'),
  "terms_accepted_at" timestamptz,
  "terms_accepted_by" uuid references auth.users (id) on delete set null,
  "blocked_until" timestamptz,
  "last_synced_at" timestamptz,
  "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "provider", "name")
);
create index sync_connections_created_by_idx on "better_supabase"."sync_connections" ("created_by") where "created_by" is not null;
create index sync_connections_terms_by_idx on "better_supabase"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "better_supabase"."sync_connections" enable row level security;
revoke all on "better_supabase"."sync_connections" from public, anon, authenticated;
grant select on "better_supabase"."sync_connections" to authenticated;
grant all on "better_supabase"."sync_connections" to service_role;
create policy bsb_sync_connections_read on "better_supabase"."sync_connections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table "better_supabase"."sync_id_maps" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "remote_id" text not null constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200),
  "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200),
  "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200),
  "synced_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id"),
  unique ("connection_id", "entity", "remote_id")
);
create index sync_id_maps_tenant_idx on "better_supabase"."sync_id_maps" ("tenant_id", "connection_id");
alter table "better_supabase"."sync_id_maps" enable row level security;
revoke all on "better_supabase"."sync_id_maps" from public, anon, authenticated;
grant select on "better_supabase"."sync_id_maps" to authenticated;
grant all on "better_supabase"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_read on "better_supabase"."sync_id_maps"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table "better_supabase"."sync_states" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull')),
  "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped')),
  "payload_hash" text not null constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200),
  "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1),
  "next_attempt_at" timestamptz not null default now(),
  "claim" uuid,
  "lease_expires_at" timestamptz,
  "remote_id" text,
  "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100),
  "synced_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id", "direction")
);
create index sync_states_due_idx on "better_supabase"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index sync_states_tenant_idx on "better_supabase"."sync_states" ("tenant_id", "status", "updated_at" desc);
alter table "better_supabase"."sync_states" enable row level security;
revoke all on "better_supabase"."sync_states" from public, anon, authenticated;
grant select on "better_supabase"."sync_states" to authenticated;
grant all on "better_supabase"."sync_states" to service_role;
create policy bsb_sync_states_read on "better_supabase"."sync_states"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
create table "better_supabase"."sync_connection_cursors" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "stream" text not null constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "cursor" jsonb not null,
  "updated_at" timestamptz not null default now(),
  primary key ("connection_id", "stream")
);
create index sync_connection_cursors_tenant_idx on "better_supabase"."sync_connection_cursors" ("tenant_id");
alter table "better_supabase"."sync_connection_cursors" enable row level security;
revoke all on "better_supabase"."sync_connection_cursors" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table "better_supabase"."sync_connection_webhook_keys" (
  "tenant_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "dedupe_key" text not null constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300),
  "received_at" timestamptz not null default now(),
  primary key ("connection_id", "dedupe_key")
);
create index sync_connection_webhook_keys_tenant_idx on "better_supabase"."sync_connection_webhook_keys" ("tenant_id");
create index sync_connection_webhook_keys_received_idx on "better_supabase"."sync_connection_webhook_keys" ("received_at");
alter table "better_supabase"."sync_connection_webhook_keys" enable row level security;
revoke all on "better_supabase"."sync_connection_webhook_keys" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_webhook_keys" to service_role;
create or replace function "better_supabase"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_connections"
    where "tenant_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "better_supabase"."sync_connections" ("tenant_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "better_supabase"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "better_supabase"."sync_connections" where "id" = v_id;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "better_supabase"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "better_supabase"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  null;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "better_supabase"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connections" where "id" = v_conn."id";
  null;
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "better_supabase"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "better_supabase"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "better_supabase"."sync_connections" x where x."tenant_id" = list_sync_connections.tenant
$$;
revoke execute on function "better_supabase"."list_sync_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "better_supabase"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "better_supabase"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "better_supabase"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = request_sync.connection_id and "tenant_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "better_supabase"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "better_supabase"."sync_states" ("tenant_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "better_supabase"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "better_supabase"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "better_supabase"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."tenant_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "better_supabase"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."tenant_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "better_supabase"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "better_supabase"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "better_supabase"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_conn "better_supabase"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "better_supabase"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "better_supabase"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'conflict' then
    update "better_supabase"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  else
    update "better_supabase"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "better_supabase"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "better_supabase"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "better_supabase"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    null;
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "better_supabase"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "better_supabase"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "better_supabase"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."sync_states" x
    where x."tenant_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "better_supabase"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "better_supabase"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."tenant_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "better_supabase"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "better_supabase"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "better_supabase"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "better_supabase"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "better_supabase"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "better_supabase"."sync_connection_cursors" ("tenant_id", "connection_id", "stream", "cursor")
  values (v_conn."tenant_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "better_supabase"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "better_supabase"."sync_connection_webhook_keys" ("tenant_id", "connection_id", "dedupe_key") values (v_conn."tenant_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "better_supabase"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "better_supabase"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."tenant_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "better_supabase"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "better_supabase"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sync_connections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_connections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_connections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_connections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_id_maps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_id_maps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_id_maps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_id_maps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_states" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_states" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_states" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_states" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- blocks.sync.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."connect_sync"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "api"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

create or replace function "api"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_sync_connection_status"($1, $2, $3) $$;
revoke execute on function "api"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "api"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_sync_connection"(connection_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_sync_connection"($1) $$;
revoke execute on function "api"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "api"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "api"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sync_connection"($1) $$;
revoke execute on function "api"."get_sync_connection"(uuid) from public, anon;
grant execute on function "api"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "api"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_sync_connections"($1) $$;
revoke execute on function "api"."list_sync_connections"(uuid) from public, anon;
grant execute on function "api"."list_sync_connections"(uuid) to authenticated, service_role;

create or replace function "api"."get_sync_credential"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sync_credential"($1) $$;
revoke execute on function "api"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_sync_credential"(uuid) to service_role;

create or replace function "api"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_sync"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "api"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

create or replace function "api"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_sync_states"($1, $2, $3) $$;
revoke execute on function "api"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "api"."claim_sync_states"(uuid, integer, integer) to service_role;

create or replace function "api"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_sync_state"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "api"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

create or replace function "api"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_sync_state"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "api"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

create or replace function "api"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."report_sync_connection_error"($1, $2, $3, $4) $$;
revoke execute on function "api"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "api"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

create or replace function "api"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_sync_state"($1, $2) $$;
revoke execute on function "api"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "api"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "api"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sync_state"($1, $2, $3, $4) $$;
revoke execute on function "api"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "api"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_sync_states"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "api"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

create or replace function "api"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."lookup_sync_id"($1, $2, $3, $4) $$;
revoke execute on function "api"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "api"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."link_sync_id"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "api"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

create or replace function "api"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sync_cursor"($1, $2) $$;
revoke execute on function "api"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."get_sync_cursor"(uuid, text) to service_role;

create or replace function "api"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."advance_sync_cursor"($1, $2, $3) $$;
revoke execute on function "api"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

create or replace function "api"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_sync_webhook"($1, $2) $$;
revoke execute on function "api"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."record_sync_webhook"(uuid, text) to service_role;

create or replace function "api"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."due_sync_connections"($1) $$;
revoke execute on function "api"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "api"."due_sync_connections"(integer) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:e71e948797d29872ca68c029fff30c70fa650a3f47987481e958d6158d22ad35
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
-- better_supabase.sync_connections is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sync_connections" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sync_connections" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sync_connections" add column if not exists "provider" text constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."sync_connections" add column if not exists "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100);
alter table "better_supabase"."sync_connections" add column if not exists "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled'));
alter table "better_supabase"."sync_connections" add column if not exists "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object');
alter table "better_supabase"."sync_connections" add column if not exists "scopes" text[] not null default '{}';
alter table "better_supabase"."sync_connections" add column if not exists "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384);
alter table "better_supabase"."sync_connections" add column if not exists "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object');
alter table "better_supabase"."sync_connections" add column if not exists "terms_accepted_at" timestamptz;
alter table "better_supabase"."sync_connections" add column if not exists "terms_accepted_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."sync_connections" add column if not exists "blocked_until" timestamptz;
alter table "better_supabase"."sync_connections" add column if not exists "last_synced_at" timestamptz;
alter table "better_supabase"."sync_connections" add column if not exists "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000);
alter table "better_supabase"."sync_connections" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."sync_connections" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."sync_connections" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "sync_connections_id_idx" on "better_supabase"."sync_connections" ("id");
create index if not exists sync_connections_created_by_idx on "better_supabase"."sync_connections" ("created_by") where "created_by" is not null;
create index if not exists sync_connections_terms_by_idx on "better_supabase"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "better_supabase"."sync_connections" enable row level security;
grant select on "better_supabase"."sync_connections" to authenticated;
grant all on "better_supabase"."sync_connections" to service_role;
create policy bsb_sync_connections_select on "better_supabase"."sync_connections"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('sync.manage')));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
-- better_supabase.sync_id_maps is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sync_id_maps" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sync_id_maps" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sync_id_maps" add column if not exists "connection_id" uuid references "better_supabase"."sync_connections" ("id") on delete cascade;
alter table "better_supabase"."sync_id_maps" add column if not exists "entity" text constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."sync_id_maps" add column if not exists "local_id" text constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200);
alter table "better_supabase"."sync_id_maps" add column if not exists "remote_id" text constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200);
alter table "better_supabase"."sync_id_maps" add column if not exists "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200);
alter table "better_supabase"."sync_id_maps" add column if not exists "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200);
alter table "better_supabase"."sync_id_maps" add column if not exists "synced_at" timestamptz not null default now();
create index if not exists "sync_id_maps_id_idx" on "better_supabase"."sync_id_maps" ("id");
create index if not exists "sync_id_maps_connection_id_idx" on "better_supabase"."sync_id_maps" ("connection_id");
create index if not exists sync_id_maps_tenant_idx on "better_supabase"."sync_id_maps" ("tenant_id", "connection_id");
alter table "better_supabase"."sync_id_maps" enable row level security;
grant select on "better_supabase"."sync_id_maps" to authenticated;
grant all on "better_supabase"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_select on "better_supabase"."sync_id_maps"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
-- better_supabase.sync_states is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sync_states" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sync_states" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sync_states" add column if not exists "connection_id" uuid references "better_supabase"."sync_connections" ("id") on delete cascade;
alter table "better_supabase"."sync_states" add column if not exists "entity" text constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."sync_states" add column if not exists "local_id" text constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200);
alter table "better_supabase"."sync_states" add column if not exists "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull'));
alter table "better_supabase"."sync_states" add column if not exists "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped'));
alter table "better_supabase"."sync_states" add column if not exists "payload_hash" text constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200);
alter table "better_supabase"."sync_states" add column if not exists "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0);
alter table "better_supabase"."sync_states" add column if not exists "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1);
alter table "better_supabase"."sync_states" add column if not exists "next_attempt_at" timestamptz not null default now();
alter table "better_supabase"."sync_states" add column if not exists "claim" uuid;
alter table "better_supabase"."sync_states" add column if not exists "lease_expires_at" timestamptz;
alter table "better_supabase"."sync_states" add column if not exists "remote_id" text;
alter table "better_supabase"."sync_states" add column if not exists "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000);
alter table "better_supabase"."sync_states" add column if not exists "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100);
alter table "better_supabase"."sync_states" add column if not exists "synced_at" timestamptz;
alter table "better_supabase"."sync_states" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."sync_states" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "sync_states_id_idx" on "better_supabase"."sync_states" ("id");
create index if not exists sync_states_due_idx on "better_supabase"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index if not exists sync_states_tenant_idx on "better_supabase"."sync_states" ("tenant_id", "status", "updated_at" desc);
alter table "better_supabase"."sync_states" enable row level security;
grant select on "better_supabase"."sync_states" to authenticated;
grant all on "better_supabase"."sync_states" to service_role;
create policy bsb_sync_states_select on "better_supabase"."sync_states"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
-- better_supabase.sync_connection_cursors is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sync_connection_cursors" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sync_connection_cursors" add column if not exists "connection_id" uuid references "better_supabase"."sync_connections" ("id") on delete cascade;
alter table "better_supabase"."sync_connection_cursors" add column if not exists "stream" text constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."sync_connection_cursors" add column if not exists "cursor" jsonb;
alter table "better_supabase"."sync_connection_cursors" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "sync_connection_cursors_connection_id_idx" on "better_supabase"."sync_connection_cursors" ("connection_id");
create index if not exists sync_connection_cursors_tenant_idx on "better_supabase"."sync_connection_cursors" ("tenant_id");
alter table "better_supabase"."sync_connection_cursors" enable row level security;
grant all on "better_supabase"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
-- better_supabase.sync_connection_webhook_keys is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sync_connection_webhook_keys" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sync_connection_webhook_keys" add column if not exists "connection_id" uuid references "better_supabase"."sync_connections" ("id") on delete cascade;
alter table "better_supabase"."sync_connection_webhook_keys" add column if not exists "dedupe_key" text constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300);
alter table "better_supabase"."sync_connection_webhook_keys" add column if not exists "received_at" timestamptz not null default now();
create index if not exists "sync_connection_webhook_keys_connection_id_idx" on "better_supabase"."sync_connection_webhook_keys" ("connection_id");
create index if not exists sync_connection_webhook_keys_tenant_idx on "better_supabase"."sync_connection_webhook_keys" ("tenant_id");
create index if not exists sync_connection_webhook_keys_received_idx on "better_supabase"."sync_connection_webhook_keys" ("received_at");
alter table "better_supabase"."sync_connection_webhook_keys" enable row level security;
grant all on "better_supabase"."sync_connection_webhook_keys" to service_role;
create or replace function "better_supabase"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_connections"
    where "tenant_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "better_supabase"."sync_connections" ("tenant_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "better_supabase"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "better_supabase"."sync_connections" where "id" = v_id;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "better_supabase"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "better_supabase"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  null;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "better_supabase"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connections" where "id" = v_conn."id";
  null;
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "better_supabase"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "better_supabase"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "better_supabase"."sync_connections" x where x."tenant_id" = list_sync_connections.tenant
$$;
revoke execute on function "better_supabase"."list_sync_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "better_supabase"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "better_supabase"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "better_supabase"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = request_sync.connection_id and "tenant_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "better_supabase"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "better_supabase"."sync_states" ("tenant_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "better_supabase"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "better_supabase"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "better_supabase"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."tenant_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "better_supabase"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."tenant_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "better_supabase"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "better_supabase"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "better_supabase"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_conn "better_supabase"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "better_supabase"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "better_supabase"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'conflict' then
    update "better_supabase"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  else
    update "better_supabase"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "better_supabase"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "better_supabase"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "better_supabase"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    null;
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."tenant_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "better_supabase"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "better_supabase"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "better_supabase"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."sync_states" x
    where x."tenant_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "better_supabase"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "better_supabase"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."tenant_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("tenant_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."tenant_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "better_supabase"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "better_supabase"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "better_supabase"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "better_supabase"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "better_supabase"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "better_supabase"."sync_connection_cursors" ("tenant_id", "connection_id", "stream", "cursor")
  values (v_conn."tenant_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "better_supabase"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "better_supabase"."sync_connection_webhook_keys" ("tenant_id", "connection_id", "dedupe_key") values (v_conn."tenant_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "better_supabase"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "better_supabase"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."tenant_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "better_supabase"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "better_supabase"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sync_connections" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('sync.manage')))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_connections" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."sync_connections" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_connections" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."sync_id_maps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_id_maps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_id_maps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_id_maps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_states" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_states" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_states" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_states" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block sync@1 managed
-- @bsb-hash sha256:8d2041c58b7b7f168470a4c2390df898b551f5f13dddc31bfcc37cb1c2ad541f
-- Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table "better_supabase"."sync_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "provider" text not null constraint bsb_sync_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null default 'default' constraint bsb_sync_connections_name_check check (length("name") >= 1 and length("name") <= 100),
  "status" text not null default 'needs_auth' constraint bsb_sync_connections_status_check check ("status" in ('active', 'paused', 'needs_auth', 'disabled')),
  "credential_ref" jsonb constraint bsb_sync_connections_credential_ref_check check ("credential_ref" is null or jsonb_typeof("credential_ref") = 'object'),
  "scopes" text[] not null default '{}',
  "settings" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_settings_check check (jsonb_typeof("settings") = 'object' and pg_column_size("settings") <= 16384),
  "conflict_policy" jsonb not null default '{}'::jsonb constraint bsb_sync_connections_conflict_policy_check check (jsonb_typeof("conflict_policy") = 'object'),
  "terms_accepted_at" timestamptz,
  "terms_accepted_by" uuid references auth.users (id) on delete set null,
  "blocked_until" timestamptz,
  "last_synced_at" timestamptz,
  "last_error" text constraint bsb_sync_connections_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "provider", "name")
);
create index sync_connections_created_by_idx on "better_supabase"."sync_connections" ("created_by") where "created_by" is not null;
create index sync_connections_terms_by_idx on "better_supabase"."sync_connections" ("terms_accepted_by") where "terms_accepted_by" is not null;
alter table "better_supabase"."sync_connections" enable row level security;
revoke all on "better_supabase"."sync_connections" from public, anon, authenticated;
grant select on "better_supabase"."sync_connections" to authenticated;
grant all on "better_supabase"."sync_connections" to service_role;
create policy bsb_sync_connections_read on "better_supabase"."sync_connections"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))));

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table "better_supabase"."sync_id_maps" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_id_maps_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_id_maps_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "remote_id" text not null constraint bsb_sync_id_maps_remote_id_check check (length("remote_id") >= 1 and length("remote_id") <= 200),
  "remote_version" text constraint bsb_sync_id_maps_remote_version_check check ("remote_version" is null or length("remote_version") <= 200),
  "content_hash" text constraint bsb_sync_id_maps_content_hash_check check ("content_hash" is null or length("content_hash") <= 200),
  "synced_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id"),
  unique ("connection_id", "entity", "remote_id")
);
create index sync_id_maps_tenant_idx on "better_supabase"."sync_id_maps" ("org_id", "connection_id");
alter table "better_supabase"."sync_id_maps" enable row level security;
revoke all on "better_supabase"."sync_id_maps" from public, anon, authenticated;
grant select on "better_supabase"."sync_id_maps" to authenticated;
grant all on "better_supabase"."sync_id_maps" to service_role;
create policy bsb_sync_id_maps_read on "better_supabase"."sync_id_maps"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table "better_supabase"."sync_states" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "entity" text not null constraint bsb_sync_states_entity_check check ("entity" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "local_id" text not null constraint bsb_sync_states_local_id_check check (length("local_id") >= 1 and length("local_id") <= 200),
  "direction" text not null default 'push' constraint bsb_sync_states_direction_check check ("direction" in ('push', 'pull')),
  "status" text not null default 'pending' constraint bsb_sync_states_status_check check ("status" in ('pending', 'syncing', 'synced', 'failed', 'conflict', 'skipped')),
  "payload_hash" text not null constraint bsb_sync_states_payload_hash_check check (length("payload_hash") >= 1 and length("payload_hash") <= 200),
  "attempts" integer not null default 0 constraint bsb_sync_states_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 8 constraint bsb_sync_states_max_attempts_check check ("max_attempts" >= 1),
  "next_attempt_at" timestamptz not null default now(),
  "claim" uuid,
  "lease_expires_at" timestamptz,
  "remote_id" text,
  "last_error" text constraint bsb_sync_states_last_error_check check ("last_error" is null or length("last_error") <= 2000),
  "last_error_code" text constraint bsb_sync_states_last_error_code_check check ("last_error_code" is null or length("last_error_code") <= 100),
  "synced_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("connection_id", "entity", "local_id", "direction")
);
create index sync_states_due_idx on "better_supabase"."sync_states" ("connection_id", "next_attempt_at") where "status" in ('pending', 'syncing');
create index sync_states_tenant_idx on "better_supabase"."sync_states" ("org_id", "status", "updated_at" desc);
alter table "better_supabase"."sync_states" enable row level security;
revoke all on "better_supabase"."sync_states" from public, anon, authenticated;
grant select on "better_supabase"."sync_states" to authenticated;
grant all on "better_supabase"."sync_states" to service_role;
create policy bsb_sync_states_read on "better_supabase"."sync_states"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))));

-- Where a pull stopped, per connection and stream. Service role only.
create table "better_supabase"."sync_connection_cursors" (
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "stream" text not null constraint bsb_sync_connection_cursors_stream_check check ("stream" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "cursor" jsonb not null,
  "updated_at" timestamptz not null default now(),
  primary key ("connection_id", "stream")
);
create index sync_connection_cursors_tenant_idx on "better_supabase"."sync_connection_cursors" ("org_id");
alter table "better_supabase"."sync_connection_cursors" enable row level security;
revoke all on "better_supabase"."sync_connection_cursors" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_cursors" to service_role;

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table "better_supabase"."sync_connection_webhook_keys" (
  "org_id" uuid not null,
  "connection_id" uuid not null references "better_supabase"."sync_connections" ("id") on delete cascade,
  "dedupe_key" text not null constraint bsb_sync_connection_webhook_keys_dedupe_key_check check (length("dedupe_key") >= 1 and length("dedupe_key") <= 300),
  "received_at" timestamptz not null default now(),
  primary key ("connection_id", "dedupe_key")
);
create index sync_connection_webhook_keys_tenant_idx on "better_supabase"."sync_connection_webhook_keys" ("org_id");
create index sync_connection_webhook_keys_received_idx on "better_supabase"."sync_connection_webhook_keys" ("received_at");
alter table "better_supabase"."sync_connection_webhook_keys" enable row level security;
revoke all on "better_supabase"."sync_connection_webhook_keys" from public, anon, authenticated;
grant all on "better_supabase"."sync_connection_webhook_keys" to service_role;
create or replace function "better_supabase"."connect_sync"(tenant uuid, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_connections";
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', connect_sync.tenant, 'sync.manage'), false)) then
    raise exception 'connecting a system needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if connect_sync.provider is null or connect_sync.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a provider is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    raise exception 'a connection needs a name of 1 to 100 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    raise exception 'credential_ref names a secret in a credential provider' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    raise exception 'settings is an object that holds no secret' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if connect_sync.scopes is null then
    raise exception 'scopes is a list' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in ('local_wins', 'remote_wins', 'last_write_wins')
  ) then
    raise exception 'conflict_policy maps an entity to local_wins, remote_wins, last_write_wins' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_connections"
    where "org_id" = connect_sync.tenant and "provider" = connect_sync.provider and "name" = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row."updated_at" is distinct from connect_sync.expected_version) then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_inserted then
    insert into "better_supabase"."sync_connections" ("org_id", "provider", "name", "status", "credential_ref", "scopes", "settings", "conflict_policy", "terms_accepted_at", "terms_accepted_by", "created_by")
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid())
    returning "id" into v_id;
  else
    v_id := v_row."id";
    v_status := v_row."status";
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update "better_supabase"."sync_connections" set
      "status" = v_status,
      "credential_ref" = coalesce(connect_sync.credential_ref, "credential_ref"),
      "scopes" = connect_sync.scopes,
      "settings" = connect_sync.settings,
      "conflict_policy" = connect_sync.conflict_policy,
      "terms_accepted_at" = case when connect_sync.accept_terms then coalesce("terms_accepted_at", now()) else "terms_accepted_at" end,
      "terms_accepted_by" = case when connect_sync.accept_terms then coalesce("terms_accepted_by", auth.uid()) else "terms_accepted_by" end,
      "blocked_until" = case when v_status = 'active' then null else "blocked_until" end,
      "last_error" = case when v_status = 'active' then null else "last_error" end,
      "updated_at" = now()
    where "id" = v_id;
  end if;
  select * into v_row from "better_supabase"."sync_connections" where "id" = v_id;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'provider', v_row."provider", 'name', v_row."name", 'status', v_row."status", 'hasCredential', v_row."credential_ref" is not null, 'scopes', to_jsonb(v_row."scopes"), 'settings', v_row."settings", 'conflictPolicy', v_row."conflict_policy", 'termsAcceptedAt', v_row."terms_accepted_at", 'termsAcceptedBy', v_row."terms_accepted_by", 'blockedUntil', v_row."blocked_until", 'lastSyncedAt', v_row."last_synced_at", 'lastError', v_row."last_error", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_row."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) from public, anon;
grant execute on function "better_supabase"."connect_sync"(uuid, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz) to authenticated, service_role;

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function "better_supabase"."set_sync_connection_status"(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = set_sync_connection_status.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."org_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if set_sync_connection_status.expected_version is not null and v_conn."updated_at" is distinct from set_sync_connection_status.expected_version then
    raise exception 'the connection changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    raise exception 'status is active, paused or disabled' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if set_sync_connection_status.status = 'active' and v_conn."credential_ref" is null then
    raise exception 'connect a credential before resuming' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  update "better_supabase"."sync_connections" set "status" = set_sync_connection_status.status,
    "blocked_until" = case when set_sync_connection_status.status = 'active' then null else "blocked_until" end,
    "last_error" = case when set_sync_connection_status.status = 'active' then null else "last_error" end,
    "updated_at" = now()
  where "id" = v_conn."id"
  returning * into v_conn;
  null;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."org_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_sync_connection_status"(uuid, text, timestamptz) to authenticated, service_role;

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function "better_supabase"."delete_sync_connection"(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = delete_sync_connection.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."org_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connections" where "id" = v_conn."id";
  null;
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn."credential_ref");
end;
$$;
revoke execute on function "better_supabase"."delete_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_connection"(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) from "better_supabase"."sync_connections" x where x."id" = get_sync_connection.connection_id
$$;
revoke execute on function "better_supabase"."get_sync_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sync_connection"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_connections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'provider', x."provider", 'name', x."name", 'status', x."status", 'hasCredential', x."credential_ref" is not null, 'scopes', to_jsonb(x."scopes"), 'settings', x."settings", 'conflictPolicy', x."conflict_policy", 'termsAcceptedAt', x."terms_accepted_at", 'termsAcceptedBy', x."terms_accepted_by", 'blockedUntil', x."blocked_until", 'lastSyncedAt', x."last_synced_at", 'lastError', x."last_error", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = x."id" group by y."status") q), '{}'::jsonb)) order by x."provider", x."name"), '[]'::jsonb)
  from "better_supabase"."sync_connections" x where x."org_id" = list_sync_connections.tenant
$$;
revoke execute on function "better_supabase"."list_sync_connections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sync_connections"(uuid) to authenticated, service_role;

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function "better_supabase"."get_sync_credential"(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync credential' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = get_sync_credential.connection_id ;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."org_id", 'termsAcceptedAt', v_conn."terms_accepted_at", 'provider', v_conn."provider", 'status', v_conn."status", 'credentialRef', v_conn."credential_ref", 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy");
end;
$$;
revoke execute on function "better_supabase"."get_sync_credential"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_credential"(uuid) to service_role;


-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function "better_supabase"."request_sync"(tenant uuid, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_states";
  v_queued boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_sync.tenant, 'sync.request'), false)) then
    raise exception 'requesting a sync needs the sync.request permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if request_sync.entity is null or request_sync.entity !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'an entity is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    raise exception 'a local id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    raise exception 'a payload hash has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    raise exception 'direction is push or pull' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = request_sync.connection_id and "org_id" = request_sync.tenant;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" = 'disabled' then
    raise exception 'the connection is disabled' using errcode = 'PT409', hint = 'SYNC_CONNECTION_DISABLED';
  end if;
  select * into v_row from "better_supabase"."sync_states"
    where "connection_id" = v_conn."id" and "entity" = request_sync.entity and "local_id" = request_sync.local_id and "direction" = request_sync.direction for update;
  if not found then
    insert into "better_supabase"."sync_states" ("org_id", "connection_id", "entity", "local_id", "direction", "payload_hash")
    values (request_sync.tenant, v_conn."id", request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;
  elsif v_row."status" = 'synced' and v_row."payload_hash" = request_sync.payload_hash then
    v_queued := false;
  elsif v_row."status" = 'syncing' and v_row."lease_expires_at" > now() then
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  else
    update "better_supabase"."sync_states" set "payload_hash" = request_sync.payload_hash, "status" = 'pending', "attempts" = 0,
      "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null, "last_error" = null, "last_error_code" = null, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
  end if;
  if v_queued then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('queued', v_queued);
end;
$$;
revoke execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."request_sync"(uuid, uuid, text, text, text, text) to authenticated, service_role;

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function "better_supabase"."claim_sync_states"(connection_id uuid, batch integer default 10, lease integer default 300)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role claims sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = claim_sync_states.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_conn."status" <> 'active' or (v_conn."blocked_until" is not null and v_conn."blocked_until" > now()) then
    return '[]'::jsonb;
  end if;
  update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = 'the lease ran out on the last attempt', "last_error_code" = 'lease_expired', "updated_at" = now()
  where "connection_id" = v_conn."id" and "status" = 'syncing' and "lease_expires_at" < now() and "attempts" >= "max_attempts";
  with picked as (
    select x."id" as id from "better_supabase"."sync_states" x
    where x."connection_id" = v_conn."id"
      and ((x."status" = 'pending' and x."next_attempt_at" <= now()) or (x."status" = 'syncing' and x."lease_expires_at" < now()))
    order by x."next_attempt_at", x."created_at"
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update "better_supabase"."sync_states" y set "status" = 'syncing', "claim" = gen_random_uuid(),
      "lease_expires_at" = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, 300), 10)),
      "attempts" = y."attempts" + 1, "updated_at" = now()
    from picked where y."id" = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t."id", 'organizationId', t."org_id", 'connectionId', t."connection_id", 'entity', t."entity", 'localId', t."local_id",
      'direction', t."direction", 'payloadHash', t."payload_hash", 'attempt', t."attempts", 'maxAttempts', t."max_attempts",
      'claim', t."claim", 'idempotencyKey', t."id"::text || ':' || t."payload_hash",
      'remoteId', (select z."remote_id" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id"),
      'remoteVersion', (select z."remote_version" from "better_supabase"."sync_id_maps" z where z."connection_id" = t."connection_id" and z."entity" = t."entity" and z."local_id" = t."local_id")
    ) order by t."next_attempt_at", t."created_at"), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_sync_states"(uuid, integer, integer) to service_role;

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function "better_supabase"."complete_sync_state"(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_again boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role completes sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = complete_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from complete_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    raise exception 'a remote id has 1 to 200 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_row."connection_id" and z."entity" = v_row."entity"
      and z."remote_id" = complete_sync_state.remote_id and z."local_id" <> v_row."local_id"
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("org_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_row."org_id", v_row."connection_id", v_row."entity", v_row."local_id", complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row."payload_hash"))
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row."payload_hash";
  update "better_supabase"."sync_states" set "status" = case when v_again then 'pending' else 'synced' end,
    "attempts" = 0, "next_attempt_at" = now(), "claim" = null, "lease_expires_at" = null,
    "remote_id" = complete_sync_state.remote_id, "last_error" = null, "last_error_code" = null,
    "synced_at" = case when v_again then "synced_at" else now() end, "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  update "better_supabase"."sync_connections" set "last_synced_at" = now(), "last_error" = null where "id" = v_row."connection_id";
  if not v_again then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_sync_state"(uuid, uuid, text, text, text) to service_role;

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from 30 seconds up to 3600, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function "better_supabase"."fail_sync_state"(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
  v_conn "better_supabase"."sync_connections";
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role fails sync work' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if fail_sync_state.kind is null or fail_sync_state.kind not in ('transient', 'rate_limited', 'unauthorized', 'conflict', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized, conflict, permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    raise exception 'scope is record or connection' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = fail_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if v_row."status" <> 'syncing' or v_row."claim" is distinct from fail_sync_state.claim then
    raise exception 'the record is not claimed with this claim, or another worker took it' using errcode = 'PT409', hint = 'SYNC_NOT_HELD';
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(30::numeric * power(2, least(greatest(v_row."attempts" - 1, 0), 20)), 3600)::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update "better_supabase"."sync_connections" set "status" = 'needs_auth', "last_error" = v_error, "updated_at" = now()
    where "id" = v_row."connection_id" returning * into v_conn;
    update "better_supabase"."sync_states" set "status" = 'pending', "attempts" = greatest("attempts" - 1, 0), "next_attempt_at" = now(),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'conflict' then
    update "better_supabase"."sync_states" set "status" = 'conflict', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  elsif fail_sync_state.kind = 'permanent' or v_row."attempts" >= v_row."max_attempts" then
    update "better_supabase"."sync_states" set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
      "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    null;
  else
    update "better_supabase"."sync_states" set "status" = 'pending', "next_attempt_at" = now() + make_interval(secs => v_delay),
      "claim" = null, "lease_expires_at" = null, "last_error" = v_error, "last_error_code" = fail_sync_state.code, "updated_at" = now()
    where "id" = v_row."id" returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update "better_supabase"."sync_connections" set "blocked_until" = greatest(coalesce("blocked_until", now()), now() + make_interval(secs => v_delay)), "last_error" = v_error
      where "id" = v_row."connection_id";
    end if;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_sync_state"(uuid, uuid, text, text, text, integer, text) to service_role;

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function "better_supabase"."report_sync_connection_error"(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reports a connection error' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    raise exception 'kind is transient, rate_limited, unauthorized or permanent' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = report_sync_connection_error.connection_id for update;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  update "better_supabase"."sync_connections" set
    "status" = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else "status" end,
    "blocked_until" = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, 30), 1), 86400)) else "blocked_until" end,
    "last_error" = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    "updated_at" = now()
  where "id" = v_conn."id" returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    null;
  end if;
  return jsonb_build_object('id', v_conn."id", 'organizationId', v_conn."org_id", 'provider', v_conn."provider", 'name', v_conn."name", 'status', v_conn."status", 'hasCredential', v_conn."credential_ref" is not null, 'scopes', to_jsonb(v_conn."scopes"), 'settings', v_conn."settings", 'conflictPolicy', v_conn."conflict_policy", 'termsAcceptedAt', v_conn."terms_accepted_at", 'termsAcceptedBy', v_conn."terms_accepted_by", 'blockedUntil', v_conn."blocked_until", 'lastSyncedAt', v_conn."last_synced_at", 'lastError', v_conn."last_error", 'createdAt', v_conn."created_at", 'updatedAt', v_conn."updated_at", 'counts', coalesce((select jsonb_object_agg(q.status, q.n) from (select y."status" as status, count(*) as n from "better_supabase"."sync_states" y where y."connection_id" = v_conn."id" group by y."status") q), '{}'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."report_sync_connection_error"(uuid, text, text, integer) to service_role;

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function "better_supabase"."resolve_sync_state"(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_states";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sync_states" where "id" = resolve_sync_state.state_id for update;
  if not found then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sync.read'), false)) then
    raise exception 'no such sync state' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sync.manage'), false)) then
    raise exception 'resolving a sync state needs the sync.manage permission' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    raise exception 'resolution is retry or skip' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if v_row."status" not in ('failed', 'conflict', 'skipped') then
    raise exception 'only a failed, conflicting or skipped record can be resolved' using errcode = 'PT409', hint = 'SYNC_NOT_RESOLVABLE';
  end if;
  update "better_supabase"."sync_states" set
    "status" = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    "attempts" = 0, "next_attempt_at" = now(), "updated_at" = now()
  where "id" = v_row."id" returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'direction', v_row."direction", 'status', v_row."status", 'payloadHash', v_row."payload_hash", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'nextAttemptAt', v_row."next_attempt_at", 'remoteId', v_row."remote_id", 'lastError', v_row."last_error", 'lastErrorCode', v_row."last_error_code", 'syncedAt', v_row."synced_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."resolve_sync_state"(uuid, text) from public, anon;
grant execute on function "better_supabase"."resolve_sync_state"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_sync_state"(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'connectionId', x."connection_id", 'entity', x."entity", 'localId', x."local_id", 'direction', x."direction", 'status', x."status", 'payloadHash', x."payload_hash", 'attempts', x."attempts", 'maxAttempts', x."max_attempts", 'nextAttemptAt', x."next_attempt_at", 'remoteId', x."remote_id", 'lastError', x."last_error", 'lastErrorCode', x."last_error_code", 'syncedAt', x."synced_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."sync_states" x
  where x."connection_id" = get_sync_state.connection_id and x."entity" = get_sync_state.entity
    and x."local_id" = get_sync_state.local_id and x."direction" = get_sync_state.direction
$$;
revoke execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_sync_state"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_sync_states"(tenant uuid, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'connectionId', q."connection_id", 'entity', q."entity", 'localId', q."local_id", 'direction', q."direction", 'status', q."status", 'payloadHash', q."payload_hash", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'nextAttemptAt', q."next_attempt_at", 'remoteId', q."remote_id", 'lastError', q."last_error", 'lastErrorCode', q."last_error_code", 'syncedAt', q."synced_at", 'createdAt', q."created_at", 'updatedAt', q."updated_at") order by q."updated_at" desc, q."id"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."sync_states" x
    where x."org_id" = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x."connection_id" = list_sync_states.connection_id)
      and (list_sync_states.status is null or x."status" = list_sync_states.status)
      and (list_sync_states.entity is null or x."entity" = list_sync_states.entity)
    order by x."updated_at" desc, x."id"
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
revoke execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_sync_states"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The mapping of a local record to its remote one, found by either id.
create or replace function "better_supabase"."lookup_sync_id"(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sync_id_maps";
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    raise exception 'name a local id or a remote id, not both and not neither' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_row from "better_supabase"."sync_id_maps" x
    where x."connection_id" = lookup_sync_id.connection_id and x."entity" = lookup_sync_id.entity
      and (x."local_id" = lookup_sync_id.local_id or x."remote_id" = lookup_sync_id.remote_id);
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."lookup_sync_id"(uuid, text, text, text) to authenticated, service_role;

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function "better_supabase"."link_sync_id"(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_row "better_supabase"."sync_id_maps";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = link_sync_id.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_conn."org_id", 'sync.manage'), false)) then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if link_sync_id.entity is null or link_sync_id.entity !~ '^[a-z][a-z0-9_-]{0,62}$' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    raise exception 'an entity, a local id and a remote id are needed' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."sync_id_maps" z where z."connection_id" = v_conn."id" and z."entity" = link_sync_id.entity
      and z."remote_id" = link_sync_id.remote_id and z."local_id" <> link_sync_id.local_id
  ) then
    raise exception 'another local record already maps to this remote id' using errcode = 'PT409', hint = 'SYNC_REMOTE_ID_TAKEN';
  end if;
  insert into "better_supabase"."sync_id_maps" ("org_id", "connection_id", "entity", "local_id", "remote_id", "remote_version", "content_hash")
  values (v_conn."org_id", v_conn."id", link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict ("connection_id", "entity", "local_id") do update set
    "remote_id" = excluded."remote_id", "remote_version" = excluded."remote_version",
    "content_hash" = excluded."content_hash", "synced_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'connectionId', v_row."connection_id", 'entity', v_row."entity", 'localId', v_row."local_id", 'remoteId', v_row."remote_id", 'remoteVersion', v_row."remote_version", 'contentHash', v_row."content_hash", 'syncedAt', v_row."synced_at");
end;
$$;
revoke execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."link_sync_id"(uuid, text, text, text, text, text) to authenticated, service_role;

-- Service role: where the pull of a stream stopped, or null.
create or replace function "better_supabase"."get_sync_cursor"(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role reads a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select x."cursor" into v_cursor from "better_supabase"."sync_connection_cursors" x
    where x."connection_id" = get_sync_cursor.connection_id and x."stream" = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
revoke execute on function "better_supabase"."get_sync_cursor"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."get_sync_cursor"(uuid, text) to service_role;

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function "better_supabase"."advance_sync_cursor"(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role moves a sync cursor' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a stream is a lowercase name' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = advance_sync_cursor.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from "better_supabase"."sync_connection_cursors" where "connection_id" = v_conn."id" and "stream" = advance_sync_cursor.stream;
    return true;
  end if;
  insert into "better_supabase"."sync_connection_cursors" ("org_id", "connection_id", "stream", "cursor")
  values (v_conn."org_id", v_conn."id", advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict ("connection_id", "stream") do update set "cursor" = excluded."cursor", "updated_at" = now();
  return true;
end;
$$;
revoke execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."advance_sync_cursor"(uuid, text, jsonb) to service_role;

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function "better_supabase"."record_sync_webhook"(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn "better_supabase"."sync_connections";
  v_new integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records a sync webhook' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    raise exception 'a delivery key has 1 to 300 characters' using errcode = '22023', hint = 'SYNC_INVALID';
  end if;
  select * into v_conn from "better_supabase"."sync_connections" where "id" = record_sync_webhook.connection_id for share;
  if not found then
    raise exception 'no such sync connection' using errcode = 'P0002', hint = 'SYNC_NOT_FOUND';
  end if;
  delete from "better_supabase"."sync_connection_webhook_keys" where "connection_id" = v_conn."id" and "received_at" < now() - interval '30 days';
  insert into "better_supabase"."sync_connection_webhook_keys" ("org_id", "connection_id", "dedupe_key") values (v_conn."org_id", v_conn."id", record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
revoke execute on function "better_supabase"."record_sync_webhook"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_sync_webhook"(uuid, text) to service_role;

-- Service role: the connections that have work to claim now.
create or replace function "better_supabase"."due_sync_connections"(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role lists due sync connections' using errcode = '42501', hint = 'SYNC_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x."id" as id, x."org_id" as tenant, x."provider" as provider,
        (select min(y."next_attempt_at") from "better_supabase"."sync_states" y where y."connection_id" = x."id" and ((y."status" = 'pending' and y."next_attempt_at" <= now()) or (y."status" = 'syncing' and y."lease_expires_at" < now()))) as due
      from "better_supabase"."sync_connections" x
      where x."status" = 'active' and (x."blocked_until" is null or x."blocked_until" <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."due_sync_connections"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."due_sync_connections"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sync_connections" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_connections" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_connections" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_connections" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_id_maps" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_id_maps" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_id_maps" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_id_maps" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sync_states" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('sync.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sync_states" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sync_states" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sync_states" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."sync_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_states"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sync_connection_cursors"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sync declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sync"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sync"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sync"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_197_sync.sql
-- better-supabase module: sync
-- @bsb-block-data sync
-- @bsb-hash sha256:0690fd5dc2f35f5b29bf66d515385743e89373a5f40622f5a1fc7c62845ce871
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
