-- ==== alone: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:64189e864293290e16dcc177337ebe3f993ab864f6c971c9f9e3b1dd8969f512
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "better_supabase"."record_shares" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write')),
  "granted_by" uuid,
  "expires_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "subject_id", "user_id")
);
create index "record_shares_user_idx" on "better_supabase"."record_shares" ("user_id", "subject_type", "tenant_id");
alter table "better_supabase"."record_shares" enable row level security;
revoke all on "better_supabase"."record_shares" from public, anon, authenticated;
grant select on "better_supabase"."record_shares" to authenticated;
grant all on "better_supabase"."record_shares" to service_role;
create policy bsb_record_shares_read on "better_supabase"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "tenant_id", "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row execute function "better_supabase"."record_share_guard"();
revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;
grant execute on function "better_supabase"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "better_supabase"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;
grant execute on function "better_supabase"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;
grant execute on function "better_supabase"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."record_shares" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."record_shares" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."record_shares" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:c7d294cff2ded91a32e6159c11667cfed21c7abd2536e18055ef9581f027bbef
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "better_supabase"."record_shares" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write')),
  "granted_by" uuid,
  "expires_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "subject_id", "user_id")
);
create index "record_shares_user_idx" on "better_supabase"."record_shares" ("user_id", "subject_type", "tenant_id");
alter table "better_supabase"."record_shares" enable row level security;
revoke all on "better_supabase"."record_shares" from public, anon, authenticated;
grant select on "better_supabase"."record_shares" to authenticated;
grant all on "better_supabase"."record_shares" to service_role;
create policy bsb_record_shares_read on "better_supabase"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "tenant_id", "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row execute function "better_supabase"."record_share_guard"();
revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;
grant execute on function "better_supabase"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "better_supabase"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  perform "better_supabase".emit_event('record_share.created', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at"), 'record-shares/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/record-shares');
  perform better_supabase.audit_event(
    event_type => 'record_share.created',
    category => 'access',
    target_type => 'record_share',
    record_id => v_row."id"::text,
    summary => 'shared ' || v_row."subject_type" || '/' || v_row."subject_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('record_share.revoked', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at"), 'record-shares/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/record-shares');
  perform better_supabase.audit_event(
    event_type => 'record_share.revoked',
    category => 'access',
    target_type => 'record_share',
    record_id => v_row."id"::text,
    summary => 'revoked the share of ' || v_row."subject_type" || '/' || v_row."subject_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;
grant execute on function "better_supabase"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;
grant execute on function "better_supabase"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."record_shares" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."record_shares" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."record_shares" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.record_shares deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"record_share","event_prefix":"record_share"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:fe9f699a42a3632b533cf40c27aa5f6fe754c757d7e08043256228917faebb1a
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "app_private"."record_shares" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write')),
  "granted_by" uuid,
  "expires_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "subject_id", "user_id")
);
create index "record_shares_user_idx" on "app_private"."record_shares" ("user_id", "subject_type", "tenant_id");
alter table "app_private"."record_shares" enable row level security;
revoke all on "app_private"."record_shares" from public, anon, authenticated;
grant select on "app_private"."record_shares" to authenticated;
grant all on "app_private"."record_shares" to service_role;
create policy bsb_record_shares_read on "app_private"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "app_private"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "tenant_id", "subject_type", "subject_id", "user_id" on "app_private"."record_shares"
  for each row execute function "app_private"."record_share_guard"();
revoke execute on function "app_private"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "app_private"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "app_private"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "app_private"."shared_record_ids"(text, text) from public, anon;
grant execute on function "app_private"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "app_private"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "app_private"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "app_private"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "app_private"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "app_private"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "app_private"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "app_private"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "app_private"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "app_private"."record_shares" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."revoke_record_share"(uuid) from public, anon;
grant execute on function "app_private"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "app_private"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "app_private"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "app_private"."list_record_shares"(text, text) from public, anon;
grant execute on function "app_private"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "app_private"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "app_private"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "app_private"."list_shared_with_me"(text) from public, anon;
grant execute on function "app_private"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."record_shares" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."record_shares" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."record_shares" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."record_shares" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:399ae3b6ca543c82d77c831d932ae360954d1a5efcf93a0e635d10bb1fdae977
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "better_supabase"."record_shares" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write')),
  "granted_by" uuid,
  "expires_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "subject_id", "user_id")
);
create index "record_shares_user_idx" on "better_supabase"."record_shares" ("user_id", "subject_type", "tenant_id");
alter table "better_supabase"."record_shares" enable row level security;
revoke all on "better_supabase"."record_shares" from public, anon, authenticated;
grant select on "better_supabase"."record_shares" to authenticated;
grant all on "better_supabase"."record_shares" to service_role;
create policy bsb_record_shares_read on "better_supabase"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "tenant_id", "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row execute function "better_supabase"."record_share_guard"();
revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;
grant execute on function "better_supabase"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "better_supabase"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;
grant execute on function "better_supabase"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;
grant execute on function "better_supabase"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."record_shares" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."record_shares" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."record_shares" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- blocks.record-shares.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."shared_record_ids"($1, $2) $$;
revoke execute on function "api"."shared_record_ids"(text, text) from public, anon;
grant execute on function "api"."shared_record_ids"(text, text) to authenticated, service_role;

create or replace function "api"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."record_shared"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "api"."record_shared"(text, text, text, text) to authenticated, service_role;

create or replace function "api"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."share_record"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "api"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

create or replace function "api"."revoke_record_share"(share_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revoke_record_share"($1) $$;
revoke execute on function "api"."revoke_record_share"(uuid) from public, anon;
grant execute on function "api"."revoke_record_share"(uuid) to authenticated, service_role;

create or replace function "api"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_record_shares"($1, $2) $$;
revoke execute on function "api"."list_record_shares"(text, text) from public, anon;
grant execute on function "api"."list_record_shares"(text, text) to authenticated, service_role;

create or replace function "api"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_shared_with_me"($1) $$;
revoke execute on function "api"."list_shared_with_me"(text) from public, anon;
grant execute on function "api"."list_shared_with_me"(text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:592ffaab1870d16273769209bf33360196ccf44481e9b84143d692b9dc2303fb
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
-- better_supabase.record_shares is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."record_shares" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."record_shares" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."record_shares" add column if not exists "subject_type" text constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."record_shares" add column if not exists "subject_id" text constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."record_shares" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."record_shares" add column if not exists "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write'));
alter table "better_supabase"."record_shares" add column if not exists "granted_by" uuid;
alter table "better_supabase"."record_shares" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."record_shares" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "record_shares_user_idx" on "better_supabase"."record_shares" ("user_id", "subject_type", "tenant_id");
alter table "better_supabase"."record_shares" enable row level security;
grant select on "better_supabase"."record_shares" to authenticated;
grant all on "better_supabase"."record_shares" to service_role;
create policy bsb_record_shares_select on "better_supabase"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "tenant_id", "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row execute function "better_supabase"."record_share_guard"();
revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;
grant execute on function "better_supabase"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "better_supabase"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;
grant execute on function "better_supabase"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;
grant execute on function "better_supabase"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."record_shares" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."record_shares" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."record_shares" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:3d3a7cf616a8675a3ad0b2b1138cf81f7020073b05a59c11d3b82505164770c3
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "better_supabase"."record_shares" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null constraint bsb_record_shares_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_record_shares_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "level" text not null default 'read' constraint bsb_record_shares_level_check check ("level" in ('read', 'write')),
  "granted_by" uuid,
  "expires_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("org_id", "subject_type", "subject_id", "user_id")
);
create index "record_shares_user_idx" on "better_supabase"."record_shares" ("user_id", "subject_type", "org_id");
alter table "better_supabase"."record_shares" enable row level security;
revoke all on "better_supabase"."record_shares" from public, anon, authenticated;
grant select on "better_supabase"."record_shares" to authenticated;
grant all on "better_supabase"."record_shares" to service_role;
create policy bsb_record_shares_read on "better_supabase"."record_shares"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (case new."subject_type"

      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if null::text is distinct from new."org_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."org_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;
create trigger "bsb_record_shares_guard" before insert or update of "org_id", "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row execute function "better_supabase"."record_share_guard"();
revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids"(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."org_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;
grant execute on function "better_supabase"."shared_record_ids"(text, text) to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared"(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."org_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."org_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;
revoke execute on function "better_supabase"."record_shared"(text, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_shared"(text, text, text, text) to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record"(tenant uuid, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type

      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type

      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type

      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("org_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("org_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz) to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share"(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", (case v_row."subject_type"

      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_record_share"(uuid) to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type

      else null
    end);
  v_tenant text := null::text;
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."org_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;
grant execute on function "better_supabase"."list_record_shares"(text, text) to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me"(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."org_id" = any(array(select better_supabase.member_organization_ids()))
$$;
revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;
grant execute on function "better_supabase"."list_shared_with_me"(text) to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."record_shares" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."record_shares" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."record_shares" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
