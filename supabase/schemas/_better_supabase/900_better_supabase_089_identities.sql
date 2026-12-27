-- better-supabase module: identities
-- @bsb-block identities@1 managed
-- @bsb-hash sha256:05368bf17117b1dada1cf0e798cdab6a8e998f72d622982437b3d246bcfcfb29
-- Links an email address or a chat user to an app user or a contact. Rows come only from a one-time code the signed-in user issues and the service redeems, or from a confirmed address in auth.users.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Maps an email address or a chat user to an app user or a contact. Rows
-- come from a link code the signed-in user issued and the service redeemed
-- (redeem_identity_link), or from a confirmed address in auth.users
-- (link_verified_email). Users read and delete their own; nobody inserts or
-- updates directly.
create table "better_supabase"."identity_links" (
  "id"         uuid        primary key default gen_random_uuid(),
  "kind"       text        not null constraint bsb_identity_links_kind_check
    check ("kind" in ('email', 'chat')),
  "provider"   text        constraint bsb_identity_links_provider_check
    check (length("provider") >= 1 and length("provider") <= 100),
  "value"      text        not null constraint bsb_identity_links_value_check
    check (length("value") >= 1 and length("value") <= 500),
  "workspace"  text        constraint bsb_identity_links_workspace_check
    check (length("workspace") >= 1 and length("workspace") <= 200),
  "user_id"    uuid        references auth.users (id) on delete cascade,
  "contact_id" uuid,
  "source"     text        not null constraint bsb_identity_links_source_check
    check ("source" in ('link', 'verified_email')),
  "created_at" timestamptz not null default now(),
  constraint bsb_identity_links_one_target check (num_nonnulls("user_id", "contact_id") = 1),
  constraint bsb_identity_links_email_lower check ("kind" <> 'email' or "value" = lower("value")),
  constraint identity_links_identity_key unique nulls
    not distinct ("kind", "provider", "value", "workspace")
);

create index identity_links_user_idx on "better_supabase"."identity_links" ("user_id");

create index identity_links_contact_idx on "better_supabase"."identity_links" ("contact_id");

alter table "better_supabase"."identity_links"
  enable row level security;

revoke all on "better_supabase"."identity_links" from public, anon, authenticated;

grant select, delete on "better_supabase"."identity_links" to authenticated;

grant all on "better_supabase"."identity_links" to service_role;

create policy bsb_identity_links_own_read on "better_supabase"."identity_links"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

create policy bsb_identity_links_own_delete on "better_supabase"."identity_links"
  for delete
  to authenticated
  using (("user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()));

-- One-time link codes, stored as SHA-256. No policy: only the functions below read them.
create table "better_supabase"."identity_link_codes" (
  "id"         uuid        primary key default gen_random_uuid(),
  "user_id"    uuid        not null references auth.users (id) on delete cascade,
  "kind"       text        not null constraint bsb_identity_link_codes_kind_check
    check ("kind" in ('email', 'chat')),
  "provider"   text        constraint bsb_identity_link_codes_provider_check
    check (length("provider") >= 1 and length("provider") <= 100),
  "code_hash"  text        not null unique,
  "expires_at" timestamptz not null,
  "used_at"    timestamptz,
  "created_at" timestamptz not null default now()
);

create index identity_link_codes_user_idx on "better_supabase"."identity_link_codes" ("user_id");

alter table "better_supabase"."identity_link_codes"
  enable row level security;

revoke all on "better_supabase"."identity_link_codes" from public, anon, authenticated;

grant all on "better_supabase"."identity_link_codes" to service_role;

-- Issues a one-time code for the caller to hand to the bot or the mail
-- side. Issuing replaces the caller's unused codes for the same kind and
-- provider. Returns the code once.
create or replace function "better_supabase"."begin_identity_link" (
  kind     text,
  provider text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_code text := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  v_expires timestamptz := now() + interval '10 minutes';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'sign in to link an identity' using errcode = '42501', hint = 'IDENTITY_SIGN_IN_REQUIRED';
  end if;
  if begin_identity_link.kind is null or begin_identity_link.kind not in ('email', 'chat') then
    raise exception 'kind must be email or chat' using errcode = '22023', hint = 'IDENTITY_KIND';
  end if;
  delete from "better_supabase"."identity_link_codes"
  where "user_id" = v_user and "kind" = begin_identity_link.kind
    and "provider" is not distinct from begin_identity_link.provider
    and "used_at" is null;
  insert into "better_supabase"."identity_link_codes" ("user_id", "kind", "provider", "code_hash", "expires_at")
  values (v_user, begin_identity_link.kind, begin_identity_link.provider, encode(extensions.digest(convert_to(v_code, 'utf8'), 'sha256'), 'hex'), v_expires);
  return jsonb_build_object('code', v_code, 'expires_at', v_expires);
end;
$$;

revoke execute on function "better_supabase"."begin_identity_link"(text, text) from public, anon;

grant execute
  on function "better_supabase"."begin_identity_link"(text, text)
  to authenticated, service_role;

-- Binds the identity the bot or mail side saw to the user who issued the
-- code. A used, expired or unknown code, or an identity someone else holds,
-- is refused. Service role only: the caller vouches for the identity.
create or replace function "better_supabase"."redeem_identity_link" (
  code      text,
  kind      text,
  provider  text,
  value     text,
  workspace text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_code_id uuid;
  v_user uuid;
  v_value text := case when redeem_identity_link.kind = 'email' then lower(trim(redeem_identity_link.value)) else redeem_identity_link.value end;
  v_link "better_supabase"."identity_links";
begin
  if redeem_identity_link.code is null or v_value is null or length(v_value) = 0 then
    raise exception 'invalid or expired link code' using errcode = '22023', hint = 'IDENTITY_LINK_INVALID';
  end if;
  select "id", "user_id" into v_code_id, v_user
  from "better_supabase"."identity_link_codes"
  where "code_hash" = encode(extensions.digest(convert_to(upper(regexp_replace(redeem_identity_link.code, '[^0-9A-Za-z]', '', 'g')), 'utf8'), 'sha256'), 'hex')
    and "kind" = redeem_identity_link.kind
    and "provider" is not distinct from redeem_identity_link.provider
    and "used_at" is null
    and "expires_at" > now()
  for update;
  if not found then
    raise exception 'invalid or expired link code' using errcode = '22023', hint = 'IDENTITY_LINK_INVALID';
  end if;
  update "better_supabase"."identity_link_codes" set "used_at" = now() where "id" = v_code_id;
  select * into v_link from "better_supabase"."identity_links"
  where "kind" = redeem_identity_link.kind
    and "provider" is not distinct from redeem_identity_link.provider
    and "value" = v_value
    and "workspace" is not distinct from redeem_identity_link.workspace;
  if found then
    if v_link."user_id" is distinct from v_user then
      raise exception 'this identity is linked to someone else' using errcode = '23505', hint = 'IDENTITY_TAKEN';
    end if;
  else
    insert into "better_supabase"."identity_links" ("kind", "provider", "value", "workspace", "user_id", "source")
    values (redeem_identity_link.kind, redeem_identity_link.provider, v_value, redeem_identity_link.workspace, v_user, 'link')
    returning * into v_link;
  end if;
  return jsonb_build_object('id', v_link."id", 'user_id', v_user);
end;
$$;

revoke execute
  on function "better_supabase"."redeem_identity_link"(text, text, text, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."redeem_identity_link"(text, text, text, text, text)
  to service_role;

-- The link for an identity: {kind: 'user', userId} or {kind: 'contact',
-- contactId}, or null. An email address also matches a row stored without
-- a provider or workspace, such as a verified address.
create or replace function "better_supabase"."principal_by_identity" (
  kind      text,
  provider  text,
  value     text,
  workspace text default null
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select case when "user_id" is not null
    then jsonb_build_object('kind', 'user', 'userId', "user_id")
    else jsonb_build_object('kind', 'contact', 'contactId', "contact_id")
  end
  from "better_supabase"."identity_links"
  where "kind" = principal_by_identity.kind
    and "value" = case when principal_by_identity.kind = 'email' then lower(trim(principal_by_identity.value)) else principal_by_identity.value end
    and ("provider" is not distinct from principal_by_identity.provider or ("kind" = 'email' and "provider" is null))
    and ("workspace" is not distinct from principal_by_identity.workspace or ("kind" = 'email' and "workspace" is null))
  order by "provider" is null, "workspace" is null
  limit 1
$$;

revoke execute
  on function "better_supabase"."principal_by_identity"(text, text, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."principal_by_identity"(text, text, text, text)
  to service_role;

-- Creates the email identity for a user whose address is confirmed. Does
-- nothing for an unconfirmed address or one that is already linked.
create or replace function "better_supabase"."link_verified_email" (
  user_id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_email text;
begin
  select lower(trim(u.email)) into v_email
  from auth.users u
  where u.id = link_verified_email.user_id and u.email_confirmed_at is not null and u.email is not null and length(trim(u.email)) > 0;
  if v_email is null then
    return false;
  end if;
  insert into "better_supabase"."identity_links" ("kind", "value", "user_id", "source")
  values ('email', v_email, link_verified_email.user_id, 'verified_email')
  on conflict ("kind", "provider", "value", "workspace") do nothing;
  return found;
end;
$$;

revoke execute
  on function "better_supabase"."link_verified_email"(uuid)
  from public, anon, authenticated;

grant execute on function "better_supabase"."link_verified_email"(uuid) to service_role;

-- Creates the email identities for users confirmed before the module was installed.
create or replace function "better_supabase"."backfill_verified_emails"()
  returns integer
  language sql
  security definer
  set search_path = ''
  as $$
  select count(*)::integer from auth.users u
  where u.email_confirmed_at is not null and "better_supabase"."link_verified_email"(u.id)
$$;

revoke execute
  on function "better_supabase"."backfill_verified_emails"()
  from public, anon, authenticated;

grant execute on function "better_supabase"."backfill_verified_emails"() to service_role;

-- The caller's identities, through the read policy.
create or replace function "better_supabase"."my_identities"()
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', "id", 'kind', "kind", 'provider', "provider", 'value', "value",
    'workspace', "workspace", 'source', "source", 'created_at', "created_at"
  ) order by "created_at"), '[]'::jsonb)
  from "better_supabase"."identity_links"
  where "user_id" = (select auth.uid())
$$;

revoke execute on function "better_supabase"."my_identities"() from public, anon;

grant execute on function "better_supabase"."my_identities"() to authenticated, service_role;

-- Removes one of the caller's identities, through the delete policy.
create or replace function "better_supabase"."unlink_identity" (
  id uuid
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  delete from "better_supabase"."identity_links" where "id" = unlink_identity.id and "user_id" = (select auth.uid());
  return found;
end;
$$;

revoke execute on function "better_supabase"."unlink_identity"(uuid) from public, anon;

grant execute on function "better_supabase"."unlink_identity"(uuid) to authenticated, service_role;

-- Keeps the email identity of each user equal to the confirmed address in
-- auth.users. An address another user or contact holds stays theirs.
create or replace function "better_supabase"."on_auth_user_email"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  begin
    if tg_op = 'UPDATE' and old.email is distinct from new.email then
      delete from "better_supabase"."identity_links"
      where "user_id" = new.id and "kind" = 'email' and "source" = 'verified_email';
    end if;
    perform "better_supabase"."link_verified_email"(new.id);
  exception when others then
    raise warning 'No email identity for user %: % (SQLSTATE %)', new.id, sqlerrm, sqlstate;
  end;
  return new;
end;
$$;

revoke execute on function "better_supabase"."on_auth_user_email"() from public, anon, authenticated;

-- What identities declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_identities"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"identities","level":0,"tables":[
  {"name":"better_supabase.identity_links","table":"\"better_supabase\".\"identity_links\"","user":"user_id","restore":false},
  {"name":"better_supabase.identity_link_codes","table":"\"better_supabase\".\"identity_link_codes\"","user":"user_id","export":false,"restore":false}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_identities"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_identities"() to service_role;

-- blocks.identities.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."begin_identity_link" (
  kind     text,
  provider text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."begin_identity_link"($1, $2) $$;

revoke execute on function "api"."begin_identity_link"(text, text) from public, anon;

grant execute on function "api"."begin_identity_link"(text, text) to authenticated, service_role;

create or replace function "api"."redeem_identity_link" (
  code      text,
  kind      text,
  provider  text,
  value     text,
  workspace text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."redeem_identity_link"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."redeem_identity_link"(text, text, text, text, text)
  from public, anon, authenticated;

grant execute on function "api"."redeem_identity_link"(text, text, text, text, text) to service_role;

create or replace function "api"."principal_by_identity" (
  kind      text,
  provider  text,
  value     text,
  workspace text default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."principal_by_identity"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."principal_by_identity"(text, text, text, text)
  from public, anon, authenticated;

grant execute on function "api"."principal_by_identity"(text, text, text, text) to service_role;

create or replace function "api"."link_verified_email" (
  user_id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."link_verified_email"($1) $$;

revoke execute on function "api"."link_verified_email"(uuid) from public, anon, authenticated;

grant execute on function "api"."link_verified_email"(uuid) to service_role;

create or replace function "api"."backfill_verified_emails"()
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."backfill_verified_emails"() $$;

revoke execute on function "api"."backfill_verified_emails"() from public, anon, authenticated;

grant execute on function "api"."backfill_verified_emails"() to service_role;

create or replace function "api"."my_identities"()
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."my_identities"() $$;

revoke execute on function "api"."my_identities"() from public, anon;

grant execute on function "api"."my_identities"() to authenticated, service_role;

create or replace function "api"."unlink_identity" (
  id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."unlink_identity"($1) $$;

revoke execute on function "api"."unlink_identity"(uuid) from public, anon;

grant execute on function "api"."unlink_identity"(uuid) to authenticated, service_role;
