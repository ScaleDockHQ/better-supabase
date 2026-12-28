-- better-supabase module: state-machine
-- @bsb-block state-machine@5 managed
-- @bsb-hash sha256:a1308a18a4bba38e99089c16fadc000302089c242a6958160bcafedffc57b66b
-- Allowed status transitions as the caller, a history row and a <record>.status_changed event. A machine can also write a stages timeline and keep a lifecycle row (pause, flags, pinned version). Each machine is a subject table named in options.machines, or a config.recordTypes type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- large_app.status_history is the app's table, and it has every column this block needs.
create index if not exists status_history_subject_idx
  on "large_app"."status_history" ("subject_type", "subject_id", "created_at" desc, "id" desc);

alter table "large_app"."status_history"
  enable row level security;

grant select on "large_app"."status_history" to authenticated;

grant all on "large_app"."status_history" to service_role;

create policy bsb_status_history_select on "large_app"."status_history"
  for select
  to authenticated
  using (false);

create table "better_supabase"."status_stages" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null,
  "subject_id"   text        not null,
  "label"        text        not null,
  "outcome"      text,
  "display"      integer     not null,
  "cleared_at"   timestamptz,
  "created_at"   timestamptz not null default now()
);

create index status_stages_subject_idx
  on "better_supabase"."status_stages" ("subject_type", "subject_id");

alter table "better_supabase"."status_stages"
  enable row level security;

revoke all on "better_supabase"."status_stages" from public, anon, authenticated;

grant select on "better_supabase"."status_stages" to authenticated;

grant all on "better_supabase"."status_stages" to service_role;

create policy bsb_status_stages_read on "better_supabase"."status_stages"
  for select
  to authenticated
  using (false);

create table "better_supabase"."subject_lifecycles" (
  "id"               uuid        primary key default gen_random_uuid(),
  "tenant_id"        uuid        not null,
  "subject_type"     text        not null,
  "subject_id"       text        not null,
  "version"          integer     not null default 1,
  "flags"            text[]      not null default '{}',
  "paused_at"        timestamptz,
  "pause_expires_at" timestamptz,
  "pause_reason"     text,
  "paused_by"        uuid,
  "created_at"       timestamptz not null default now(),
  "updated_at"       timestamptz not null default now(),
  unique ("subject_type", "subject_id")
);

create index subject_lifecycles_paused_idx
  on "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type")
  where "paused_at" is not null;

alter table "better_supabase"."subject_lifecycles"
  enable row level security;

revoke all on "better_supabase"."subject_lifecycles" from public, anon, authenticated;

grant select on "better_supabase"."subject_lifecycles" to authenticated;

grant all on "better_supabase"."subject_lifecycles" to service_role;

create policy bsb_subject_lifecycles_read on "better_supabase"."subject_lifecycles"
  for select
  to authenticated
  using (false);

-- Sets the status as the caller, so the subject table's policies decide
-- whether they may update the record; the trigger checks the edge. actor
-- carries the name, email, ip and userAgent the history row keeps, e.g. for
-- a portal visitor who isn't an auth user, and the id of the user the
-- service role acts for.
create or replace function "better_supabase"."transition" (
  subject_type text,
  subject_id   text,
  to_status    text,
  reason       text  default null,
  actor        jsonb default null
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
begin
  perform set_config('better_supabase.transition_reason', coalesce(transition.reason, ''), true);
  if transition.actor is not null then
    if jsonb_typeof(transition.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'STATE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(transition.actor ->> 'ip', '')::inet, nullif(transition.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'STATE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(transition.actor::text, '') else coalesce(nullif(transition.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_status_transition"(text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::text, $2::text, $3::text)', v_hook::oid::regproc)
        using transition.subject_type, transition.subject_id, transition.to_status;
    end if;
  end;
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  v_found := found;
  perform set_config('better_supabase.transition_reason', '', true);
  perform set_config('better_supabase.transition_actor', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_status_transition"(text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::text, $2::text)', v_hook::oid::regproc)
        using transition.subject_type, transition.to_status;
    end if;
  end;
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."transition"(text, text, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."transition"(text, text, text, text, jsonb)
  to authenticated, service_role;

create table "better_supabase"."status_action_requests" (
  tenant_id       text        not null,
  subject_type    text        not null,
  subject_id      text        not null,
  action          text        not null,
  idempotency_key text        not null,
  result          jsonb       not null,
  created_at      timestamptz not null default now(),
  primary key (tenant_id, idempotency_key)
);

alter table "better_supabase"."status_action_requests"
  enable row level security;

grant select, delete on "better_supabase"."status_action_requests" to service_role;

-- Runs one named machine action with idempotency, expected status and lock handling.

create or replace function "better_supabase"."run_action" (
  subject_type     text,
  subject_id       text,
  action           text,
  input            jsonb       default '{}'::jsonb,
  idempotency_key  text        default null,
  expected_version timestamptz default null,
  expected_status  text        default null,
  reason           text        default null
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_from text;
  v_to text;
  v_tenant text;
  v_result jsonb;
  v_cached jsonb;
  v_out jsonb;
begin
  raise exception 'unknown state machine' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
end;
$$;

revoke execute
  on function "better_supabase"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  to authenticated, service_role;

-- Pauses the record until a time (or until resume_lifecycle when null); the
-- trigger refuses transitions meanwhile (STATE_PAUSED). As the caller.
create or replace function "better_supabase"."pause_lifecycle" (
  subject_type text,
  subject_id   text,
  until        timestamptz,
  reason       text
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', pause_lifecycle.subject_type, 'id', pause_lifecycle.subject_id, 'op', 'pause', 'until', pause_lifecycle.until, 'reason', pause_lifecycle.reason))::text, true);
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute
  on function "better_supabase"."pause_lifecycle"(text, text, timestamptz, text)
  from public, anon;

grant execute
  on function "better_supabase"."pause_lifecycle"(text, text, timestamptz, text)
  to authenticated, service_role;

-- Ends a pause. Returns false when the record wasn't paused. As the caller.
create or replace function "better_supabase"."resume_lifecycle" (
  subject_type text,
  subject_id   text
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', resume_lifecycle.subject_type, 'id', resume_lifecycle.subject_id, 'op', 'resume'))::text, true);
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute on function "better_supabase"."resume_lifecycle"(text, text) from public, anon;

grant execute
  on function "better_supabase"."resume_lifecycle"(text, text)
  to authenticated, service_role;

-- Turns one of options.machines.<name>.flags on or off. Returns false when
-- the flag already had that value. As the caller.
create or replace function "better_supabase"."set_lifecycle_flag" (
  subject_type text,
  subject_id   text,
  flag         text,
  enabled      boolean
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', set_lifecycle_flag.subject_type, 'id', set_lifecycle_flag.subject_id, 'op', 'flag', 'flag', set_lifecycle_flag.flag, 'enabled', coalesce(set_lifecycle_flag.enabled, false)))::text, true);
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute
  on function "better_supabase"."set_lifecycle_flag"(text, text, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."set_lifecycle_flag"(text, text, text, boolean)
  to authenticated, service_role;

-- The record's status, progress through options.machines.<name>.order and,
-- with lifecycle: true, its flags, pause and pinned version. It runs as the
-- caller: a record they can't see is STATE_SUBJECT_NOT_FOUND.
create or replace function "better_supabase"."status_state" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_status text;
  v_tenant text;
  v_step integer;
  v_paused boolean := false;
  v_next text[];
begin
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
end;
$$;

revoke execute on function "better_supabase"."status_state"(text, text) from public, anon;

grant execute
  on function "better_supabase"."status_state"(text, text)
  to authenticated, service_role;

-- Batched status_state for up to 200 ids of one subject_type, as the caller.
create or replace function "better_supabase"."status_states" (
  subject_type text,
  subject_ids  text[]
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(
    jsonb_object_agg(
      id,
      "better_supabase"."status_state"(status_states.subject_type, id)
    ),
    '{}'::jsonb
  )
  from unnest(coalesce(status_states.subject_ids[1:200], '{}'::text[])) as id;
$$;

revoke execute on function "better_supabase"."status_states"(text, text[]) from public, anon;

grant execute
  on function "better_supabase"."status_states"(text, text[])
  to authenticated, service_role;

-- The record's status changes, newest first, as the caller. before and
-- before_id (the last change's createdAt and id) page back; changes that
-- share a time order by id as text in byte order, which is uuid order.

create or replace function "better_supabase"."list_status_history" (
  subject_type text,
  subject_id   text,
  before       timestamptz default null,
  before_id    text        default null,
  max_rows     integer     default 50
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
end;
$$;

revoke execute
  on function "better_supabase"."list_status_history"(text, text, timestamptz, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_status_history"(text, text, timestamptz, text, integer)
  to authenticated, service_role;

-- The record's stages timeline in display order, as the caller; empty for a
-- machine without stages: true.
create or replace function "better_supabase"."list_status_stages" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
end;
$$;

revoke execute on function "better_supabase"."list_status_stages"(text, text) from public, anon;

grant execute
  on function "better_supabase"."list_status_stages"(text, text)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."status_history"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (false)
  );

create policy bsb_tenant_scope_insert on "large_app"."status_history"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."status_history"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."status_history"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."status_stages"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (false)
  );

create policy bsb_tenant_scope_insert on "better_supabase"."status_stages"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."status_stages"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."status_stages"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subject_lifecycles"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (false)
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subject_lifecycles"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subject_lifecycles"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subject_lifecycles"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "status_history_tenant_idx" on "large_app"."status_history" ("tenant_id");

create index "status_stages_tenant_idx" on "better_supabase"."status_stages" ("tenant_id");

create index "subject_lifecycles_tenant_idx" on "better_supabase"."subject_lifecycles" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."subject_lifecycles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What state-machine declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_state_machine"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"state-machine","level":3,"tables":[
  {"name":"large_app.status_history","table":"\"large_app\".\"status_history\"","user":"actor_user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_stages","table":"\"better_supabase\".\"status_stages\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.subject_lifecycles","table":"\"better_supabase\".\"subject_lifecycles\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_action_requests","table":"\"better_supabase\".\"status_action_requests\"","tenant":"tenant_id","export":false}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_state_machine"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_state_machine"() to service_role;
