-- ==== alone: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:a3af45420555710058ad47a250fbdf94a6632463b9c516092370d9405397152a
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
create table "better_supabase"."flags" (
  "key" text primary key constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object')),
  "description" text,
  "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object'),
  "default_variant" text not null default 'off',
  "enabled" boolean not null default true,
  "archived" boolean not null default false,
  "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array'),
  "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000),
  "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array'),
  "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_flags_check check ("variants" ? "default_variant")
);
alter table "better_supabase"."flags" enable row level security;
revoke all on "better_supabase"."flags" from public, anon, authenticated;
grant all on "better_supabase"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
create table "better_supabase"."flag_overrides" (
  "id" uuid primary key default gen_random_uuid(),
  "flag_key" text not null references "better_supabase"."flags" ("key") on delete cascade on update cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200),
  "variant" text not null,
  "created_at" timestamptz not null default now(),
  constraint bsb_flag_overrides_target check (num_nonnulls("tenant_id", "user_id", "context") = 1 and ("context" is null) = ("context_key" is null)),
  constraint flag_overrides_key unique nulls not distinct ("flag_key", "tenant_id", "user_id", "context", "context_key")
);
create index flag_overrides_tenant_idx on "better_supabase"."flag_overrides" ("tenant_id");
create index flag_overrides_user_idx on "better_supabase"."flag_overrides" ("user_id");
alter table "better_supabase"."flag_overrides" enable row level security;
revoke all on "better_supabase"."flag_overrides" from public, anon, authenticated;
grant all on "better_supabase"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
create table "better_supabase"."flag_revisions" (
  "id" bigint generated always as identity primary key,
  "flag_key" text not null,
  "revision" integer not null constraint bsb_flag_revisions_revision_check check ("revision" > 0),
  "definition" jsonb not null constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object'),
  "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500),
  "changed_by" uuid references auth.users (id) on delete set null,
  "changed_at" timestamptz not null default now(),
  constraint flag_revisions_key unique ("flag_key", "revision")
);
create index flag_revisions_changed_by_idx on "better_supabase"."flag_revisions" ("changed_by");
alter table "better_supabase"."flag_revisions" enable row level security;
revoke all on "better_supabase"."flag_revisions" from public, anon, authenticated;
grant all on "better_supabase"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
create table "better_supabase"."flag_segments" (
  "name" text primary key constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "description" text,
  "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object'),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."flag_segments" enable row level security;
revoke all on "better_supabase"."flag_segments" from public, anon, authenticated;
grant all on "better_supabase"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "better_supabase"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "better_supabase"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "better_supabase"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "better_supabase"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "better_supabase"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "better_supabase"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "better_supabase"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "better_supabase"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."tenant_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."tenant_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := '{}'::text[];
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "better_supabase"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "better_supabase"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "better_supabase"."flag_bucket"(flag."key", target) < "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "better_supabase"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "better_supabase"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("better_supabase"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "better_supabase"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "better_supabase"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "better_supabase"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "better_supabase"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."tenant_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."tenant_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "better_supabase"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "better_supabase"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage (with the access module) or the service role.
create or replace function "better_supabase"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "better_supabase"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "better_supabase"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "better_supabase"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."flags" x where x."key" = upsert_flag.key);
  insert into "better_supabase"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    coalesce(d ->> 'type', 'boolean'),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("better_supabase"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "better_supabase"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "better_supabase"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    null;
  else
    null;
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "better_supabase"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "better_supabase"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "better_supabase"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "better_supabase"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "better_supabase"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "better_supabase"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "better_supabase"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "better_supabase"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "better_supabase"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "better_supabase"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "better_supabase"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "better_supabase"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "better_supabase"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."tenant_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    null;
    return true;
  end if;
  insert into "better_supabase"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict on constraint flag_overrides_key do update set "variant" = excluded."variant";
  null;
  return true;
end;
$$;

revoke execute on function "better_supabase"."list_flags"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "better_supabase"."delete_flag"(text) from public, anon;
revoke execute on function "better_supabase"."flag_history"(text) from public, anon;
revoke execute on function "better_supabase"."restore_flag"(text, integer) from public, anon;
revoke execute on function "better_supabase"."list_flag_segments"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "better_supabase"."delete_flag_segment"(text) from public, anon;
revoke execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_flags"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_history"(text) to authenticated, service_role;
grant execute on function "better_supabase"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "better_supabase"."list_flag_segments"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "better_supabase"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "better_supabase"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "better_supabase"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "better_supabase"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "better_supabase"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:e3e79718eefa984b0735cb2d3cc75befc4da8673c667f4ba49ace5c84e55e6f6
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
create table "better_supabase"."flags" (
  "key" text primary key constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object')),
  "description" text,
  "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object'),
  "default_variant" text not null default 'off',
  "enabled" boolean not null default true,
  "archived" boolean not null default false,
  "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array'),
  "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000),
  "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array'),
  "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_flags_check check ("variants" ? "default_variant")
);
alter table "better_supabase"."flags" enable row level security;
revoke all on "better_supabase"."flags" from public, anon, authenticated;
grant all on "better_supabase"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
create table "better_supabase"."flag_overrides" (
  "id" uuid primary key default gen_random_uuid(),
  "flag_key" text not null references "better_supabase"."flags" ("key") on delete cascade on update cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200),
  "variant" text not null,
  "created_at" timestamptz not null default now(),
  constraint bsb_flag_overrides_target check (num_nonnulls("tenant_id", "user_id", "context") = 1 and ("context" is null) = ("context_key" is null)),
  constraint flag_overrides_key unique nulls not distinct ("flag_key", "tenant_id", "user_id", "context", "context_key")
);
create index flag_overrides_tenant_idx on "better_supabase"."flag_overrides" ("tenant_id");
create index flag_overrides_user_idx on "better_supabase"."flag_overrides" ("user_id");
alter table "better_supabase"."flag_overrides" enable row level security;
revoke all on "better_supabase"."flag_overrides" from public, anon, authenticated;
grant all on "better_supabase"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
create table "better_supabase"."flag_revisions" (
  "id" bigint generated always as identity primary key,
  "flag_key" text not null,
  "revision" integer not null constraint bsb_flag_revisions_revision_check check ("revision" > 0),
  "definition" jsonb not null constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object'),
  "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500),
  "changed_by" uuid references auth.users (id) on delete set null,
  "changed_at" timestamptz not null default now(),
  constraint flag_revisions_key unique ("flag_key", "revision")
);
create index flag_revisions_changed_by_idx on "better_supabase"."flag_revisions" ("changed_by");
alter table "better_supabase"."flag_revisions" enable row level security;
revoke all on "better_supabase"."flag_revisions" from public, anon, authenticated;
grant all on "better_supabase"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
create table "better_supabase"."flag_segments" (
  "name" text primary key constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "description" text,
  "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object'),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."flag_segments" enable row level security;
revoke all on "better_supabase"."flag_segments" from public, anon, authenticated;
grant all on "better_supabase"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "better_supabase"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "better_supabase"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "better_supabase"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "better_supabase"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "better_supabase"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "better_supabase"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "better_supabase"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "better_supabase"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."tenant_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."tenant_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := better_supabase.tenant_entitlements(tenant);
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "better_supabase"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "better_supabase"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "better_supabase"."flag_bucket"(flag."key", target) < "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "better_supabase"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "better_supabase"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("better_supabase"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "better_supabase"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "better_supabase"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "better_supabase"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "better_supabase"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."tenant_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."tenant_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "better_supabase"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "better_supabase"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage or the service role.
create or replace function "better_supabase"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "better_supabase"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "better_supabase"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "better_supabase"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."flags" x where x."key" = upsert_flag.key);
  insert into "better_supabase"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    coalesce(d ->> 'type', 'boolean'),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("better_supabase"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "better_supabase"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "better_supabase"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    perform "better_supabase".emit_event('flag.created', jsonb_build_object('key', upsert_flag.key), 'flags/' || upsert_flag.key, null, null, 'better-supabase/flags');
  perform better_supabase.audit_event(
    event_type => 'flag.created',
    category => 'configuration',
    target_type => 'flag',
    record_id => upsert_flag.key,
    metadata => jsonb_build_object('key', upsert_flag.key)
  );
  else
    perform "better_supabase".emit_event('flag.updated', jsonb_build_object('key', upsert_flag.key), 'flags/' || upsert_flag.key, null, null, 'better-supabase/flags');
  perform better_supabase.audit_event(
    event_type => 'flag.updated',
    category => 'configuration',
    target_type => 'flag',
    record_id => upsert_flag.key,
    metadata => jsonb_build_object('key', upsert_flag.key)
  );
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "better_supabase"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "better_supabase"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "better_supabase"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "better_supabase"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "better_supabase"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "better_supabase"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "better_supabase"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "better_supabase"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "better_supabase"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "better_supabase"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "better_supabase"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  perform "better_supabase".emit_event('flag.deleted', jsonb_build_object('key', delete_flag.key), 'flags/' || delete_flag.key, null, null, 'better-supabase/flags');
  perform better_supabase.audit_event(
    event_type => 'flag.deleted',
    category => 'configuration',
    target_type => 'flag',
    record_id => delete_flag.key,
    metadata => jsonb_build_object('key', delete_flag.key)
  );
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "better_supabase"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('flags.manage'), false))) then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "better_supabase"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."tenant_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    perform "better_supabase".emit_event('flag.override_changed', jsonb_build_object('key', set_flag_override.key, 'variant', set_flag_override.variant, 'organizationId', set_flag_override.tenant::text, 'userId', set_flag_override.member, 'context', set_flag_override.context, 'contextKey', set_flag_override.context_key), 'flags/' || set_flag_override.key, (set_flag_override.tenant)::text, null, 'better-supabase/flags');
  perform better_supabase.audit_event(
    event_type => 'flag.override_changed',
    category => 'configuration',
    target_type => 'flag',
    record_id => set_flag_override.key,
    tenant => (set_flag_override.tenant)::uuid,
    metadata => jsonb_build_object('key', set_flag_override.key, 'variant', set_flag_override.variant, 'organizationId', set_flag_override.tenant::text, 'userId', set_flag_override.member, 'context', set_flag_override.context, 'contextKey', set_flag_override.context_key)
  );
    return true;
  end if;
  insert into "better_supabase"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict on constraint flag_overrides_key do update set "variant" = excluded."variant";
  perform "better_supabase".emit_event('flag.override_changed', jsonb_build_object('key', set_flag_override.key, 'variant', set_flag_override.variant, 'organizationId', set_flag_override.tenant::text, 'userId', set_flag_override.member, 'context', set_flag_override.context, 'contextKey', set_flag_override.context_key), 'flags/' || set_flag_override.key, (set_flag_override.tenant)::text, null, 'better-supabase/flags');
  perform better_supabase.audit_event(
    event_type => 'flag.override_changed',
    category => 'configuration',
    target_type => 'flag',
    record_id => set_flag_override.key,
    tenant => (set_flag_override.tenant)::uuid,
    metadata => jsonb_build_object('key', set_flag_override.key, 'variant', set_flag_override.variant, 'organizationId', set_flag_override.tenant::text, 'userId', set_flag_override.member, 'context', set_flag_override.context, 'contextKey', set_flag_override.context_key)
  );
  return true;
end;
$$;

revoke execute on function "better_supabase"."list_flags"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "better_supabase"."delete_flag"(text) from public, anon;
revoke execute on function "better_supabase"."flag_history"(text) from public, anon;
revoke execute on function "better_supabase"."restore_flag"(text, integer) from public, anon;
revoke execute on function "better_supabase"."list_flag_segments"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "better_supabase"."delete_flag_segment"(text) from public, anon;
revoke execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_flags"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_history"(text) to authenticated, service_role;
grant execute on function "better_supabase"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "better_supabase"."list_flag_segments"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "better_supabase"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "better_supabase"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "better_supabase"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "better_supabase"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "better_supabase"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What flags declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_flags"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"flags","level":2,"operations":{"manage":"flags.manage"},"tables":[
  {"name":"better_supabase.flag_overrides","table":"\"better_supabase\".\"flag_overrides\"","user":"user_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_flags"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_flags"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.flags deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"flag","event_prefix":"flag"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:703c5df06ad08d1d82539c339d09aaae6fae28c5e06fed384266709d91d62430
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
create table "app_private"."flags" (
  "key" text primary key constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object')),
  "description" text,
  "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object'),
  "default_variant" text not null default 'off',
  "enabled" boolean not null default true,
  "archived" boolean not null default false,
  "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array'),
  "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000),
  "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array'),
  "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_flags_check check ("variants" ? "default_variant")
);
alter table "app_private"."flags" enable row level security;
revoke all on "app_private"."flags" from public, anon, authenticated;
grant all on "app_private"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
create table "app_private"."flag_overrides" (
  "id" uuid primary key default gen_random_uuid(),
  "flag_key" text not null references "app_private"."flags" ("key") on delete cascade on update cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200),
  "variant" text not null,
  "created_at" timestamptz not null default now(),
  constraint bsb_flag_overrides_target check (num_nonnulls("tenant_id", "user_id", "context") = 1 and ("context" is null) = ("context_key" is null)),
  constraint flag_overrides_key unique nulls not distinct ("flag_key", "tenant_id", "user_id", "context", "context_key")
);
create index flag_overrides_tenant_idx on "app_private"."flag_overrides" ("tenant_id");
create index flag_overrides_user_idx on "app_private"."flag_overrides" ("user_id");
alter table "app_private"."flag_overrides" enable row level security;
revoke all on "app_private"."flag_overrides" from public, anon, authenticated;
grant all on "app_private"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
create table "app_private"."flag_revisions" (
  "id" bigint generated always as identity primary key,
  "flag_key" text not null,
  "revision" integer not null constraint bsb_flag_revisions_revision_check check ("revision" > 0),
  "definition" jsonb not null constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object'),
  "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500),
  "changed_by" uuid references auth.users (id) on delete set null,
  "changed_at" timestamptz not null default now(),
  constraint flag_revisions_key unique ("flag_key", "revision")
);
create index flag_revisions_changed_by_idx on "app_private"."flag_revisions" ("changed_by");
alter table "app_private"."flag_revisions" enable row level security;
revoke all on "app_private"."flag_revisions" from public, anon, authenticated;
grant all on "app_private"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
create table "app_private"."flag_segments" (
  "name" text primary key constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "description" text,
  "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object'),
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."flag_segments" enable row level security;
revoke all on "app_private"."flag_segments" from public, anon, authenticated;
grant all on "app_private"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "app_private"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "app_private"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "app_private"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "app_private"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "app_private"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "app_private"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "app_private"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "app_private"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."tenant_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."tenant_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := '{}'::text[];
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "app_private"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "app_private"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "app_private"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "app_private"."flag_bucket"(flag."key", target) < "app_private"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "app_private"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "app_private"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("app_private"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "app_private"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "app_private"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "app_private"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "app_private"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."tenant_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."tenant_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "app_private"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "app_private"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage (with the access module) or the service role.
create or replace function "app_private"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "app_private"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "app_private"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "app_private"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "app_private"."flags" x where x."key" = upsert_flag.key);
  insert into "app_private"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    coalesce(d ->> 'type', 'boolean'),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("app_private"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "app_private"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "app_private"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    null;
  else
    null;
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "app_private"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "app_private"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "app_private"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "app_private"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "app_private"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "app_private"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "app_private"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "app_private"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "app_private"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "app_private"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "app_private"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "app_private"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "app_private"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "app_private"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "app_private"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."tenant_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    null;
    return true;
  end if;
  insert into "app_private"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict on constraint flag_overrides_key do update set "variant" = excluded."variant";
  null;
  return true;
end;
$$;

revoke execute on function "app_private"."list_flags"() from public, anon;
revoke execute on function "app_private"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "app_private"."delete_flag"(text) from public, anon;
revoke execute on function "app_private"."flag_history"(text) from public, anon;
revoke execute on function "app_private"."restore_flag"(text, integer) from public, anon;
revoke execute on function "app_private"."list_flag_segments"() from public, anon;
revoke execute on function "app_private"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "app_private"."delete_flag_segment"(text) from public, anon;
revoke execute on function "app_private"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "app_private"."list_flags"() to authenticated, service_role;
grant execute on function "app_private"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "app_private"."delete_flag"(text) to authenticated, service_role;
grant execute on function "app_private"."flag_history"(text) to authenticated, service_role;
grant execute on function "app_private"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "app_private"."list_flag_segments"() to authenticated, service_role;
grant execute on function "app_private"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "app_private"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "app_private"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "app_private"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "app_private"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "app_private"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "app_private"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "app_private"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "app_private"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "app_private"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "app_private"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "app_private"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "app_private"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "app_private"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "app_private"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:366fcd0a7f6515494a6ba123480579fea892b0f9bb027fc41e7c54d0164d987b
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
create table "better_supabase"."flags" (
  "key" text primary key constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object')),
  "description" text,
  "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object'),
  "default_variant" text not null default 'off',
  "enabled" boolean not null default true,
  "archived" boolean not null default false,
  "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array'),
  "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000),
  "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array'),
  "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_flags_check check ("variants" ? "default_variant")
);
alter table "better_supabase"."flags" enable row level security;
revoke all on "better_supabase"."flags" from public, anon, authenticated;
grant all on "better_supabase"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
create table "better_supabase"."flag_overrides" (
  "id" uuid primary key default gen_random_uuid(),
  "flag_key" text not null references "better_supabase"."flags" ("key") on delete cascade on update cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200),
  "variant" text not null,
  "created_at" timestamptz not null default now(),
  constraint bsb_flag_overrides_target check (num_nonnulls("tenant_id", "user_id", "context") = 1 and ("context" is null) = ("context_key" is null)),
  constraint flag_overrides_key unique nulls not distinct ("flag_key", "tenant_id", "user_id", "context", "context_key")
);
create index flag_overrides_tenant_idx on "better_supabase"."flag_overrides" ("tenant_id");
create index flag_overrides_user_idx on "better_supabase"."flag_overrides" ("user_id");
alter table "better_supabase"."flag_overrides" enable row level security;
revoke all on "better_supabase"."flag_overrides" from public, anon, authenticated;
grant all on "better_supabase"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
create table "better_supabase"."flag_revisions" (
  "id" bigint generated always as identity primary key,
  "flag_key" text not null,
  "revision" integer not null constraint bsb_flag_revisions_revision_check check ("revision" > 0),
  "definition" jsonb not null constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object'),
  "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500),
  "changed_by" uuid references auth.users (id) on delete set null,
  "changed_at" timestamptz not null default now(),
  constraint flag_revisions_key unique ("flag_key", "revision")
);
create index flag_revisions_changed_by_idx on "better_supabase"."flag_revisions" ("changed_by");
alter table "better_supabase"."flag_revisions" enable row level security;
revoke all on "better_supabase"."flag_revisions" from public, anon, authenticated;
grant all on "better_supabase"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
create table "better_supabase"."flag_segments" (
  "name" text primary key constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "description" text,
  "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object'),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."flag_segments" enable row level security;
revoke all on "better_supabase"."flag_segments" from public, anon, authenticated;
grant all on "better_supabase"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "better_supabase"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "better_supabase"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "better_supabase"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "better_supabase"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "better_supabase"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "better_supabase"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "better_supabase"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "better_supabase"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."tenant_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."tenant_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := '{}'::text[];
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "better_supabase"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "better_supabase"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "better_supabase"."flag_bucket"(flag."key", target) < "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "better_supabase"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "better_supabase"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("better_supabase"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "better_supabase"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "better_supabase"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "better_supabase"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "better_supabase"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."tenant_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."tenant_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "better_supabase"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "better_supabase"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage (with the access module) or the service role.
create or replace function "better_supabase"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "better_supabase"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "better_supabase"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "better_supabase"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."flags" x where x."key" = upsert_flag.key);
  insert into "better_supabase"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    coalesce(d ->> 'type', 'boolean'),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("better_supabase"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "better_supabase"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "better_supabase"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    null;
  else
    null;
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "better_supabase"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "better_supabase"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "better_supabase"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "better_supabase"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "better_supabase"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "better_supabase"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "better_supabase"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "better_supabase"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "better_supabase"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "better_supabase"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "better_supabase"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "better_supabase"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "better_supabase"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."tenant_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    null;
    return true;
  end if;
  insert into "better_supabase"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict on constraint flag_overrides_key do update set "variant" = excluded."variant";
  null;
  return true;
end;
$$;

revoke execute on function "better_supabase"."list_flags"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "better_supabase"."delete_flag"(text) from public, anon;
revoke execute on function "better_supabase"."flag_history"(text) from public, anon;
revoke execute on function "better_supabase"."restore_flag"(text, integer) from public, anon;
revoke execute on function "better_supabase"."list_flag_segments"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "better_supabase"."delete_flag_segment"(text) from public, anon;
revoke execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_flags"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_history"(text) to authenticated, service_role;
grant execute on function "better_supabase"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "better_supabase"."list_flag_segments"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "better_supabase"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "better_supabase"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "better_supabase"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "better_supabase"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "better_supabase"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.flags.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."list_flags"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_flags"() $$;
revoke execute on function "api"."list_flags"() from public, anon;
grant execute on function "api"."list_flags"() to authenticated, service_role;

create or replace function "api"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_flag"($1, $2, $3) $$;
revoke execute on function "api"."upsert_flag"(text, jsonb, text) from public, anon;
grant execute on function "api"."upsert_flag"(text, jsonb, text) to authenticated, service_role;

create or replace function "api"."delete_flag"(key text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_flag"($1) $$;
revoke execute on function "api"."delete_flag"(text) from public, anon;
grant execute on function "api"."delete_flag"(text) to authenticated, service_role;

create or replace function "api"."flag_history"(key text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_history"($1) $$;
revoke execute on function "api"."flag_history"(text) from public, anon;
grant execute on function "api"."flag_history"(text) to authenticated, service_role;

create or replace function "api"."restore_flag"(key text, revision integer)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_flag"($1, $2) $$;
revoke execute on function "api"."restore_flag"(text, integer) from public, anon;
grant execute on function "api"."restore_flag"(text, integer) to authenticated, service_role;

create or replace function "api"."list_flag_segments"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_flag_segments"() $$;
revoke execute on function "api"."list_flag_segments"() from public, anon;
grant execute on function "api"."list_flag_segments"() to authenticated, service_role;

create or replace function "api"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_flag_segment"($1, $2, $3) $$;
revoke execute on function "api"."upsert_flag_segment"(text, text, jsonb) from public, anon;
grant execute on function "api"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;

create or replace function "api"."delete_flag_segment"(name text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_flag_segment"($1) $$;
revoke execute on function "api"."delete_flag_segment"(text) from public, anon;
grant execute on function "api"."delete_flag_segment"(text) to authenticated, service_role;

create or replace function "api"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_flag_override"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "api"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;

create or replace function "api"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_condition_matches"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) from public;
grant execute on function "api"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;

create or replace function "api"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_rollout_bps"($1, $2, $3) $$;
revoke execute on function "api"."flag_rollout_bps"(integer, jsonb, timestamptz) from public;
grant execute on function "api"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;

create or replace function "api"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."tenant_ids_with_flag"($1) $$;
revoke execute on function "api"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "api"."tenant_ids_with_flag"(text) to authenticated, service_role;

create or replace function "api"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_bucket"($1, $2) $$;
revoke execute on function "api"."flag_bucket"(text, text) from public;
grant execute on function "api"."flag_bucket"(text, text) to anon, authenticated, service_role;

create or replace function "api"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_evaluation"($1, $2, $3, $4) $$;
revoke execute on function "api"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;

create or replace function "api"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_enabled"($1, $2) $$;
revoke execute on function "api"."flag_enabled"(text, uuid) from public, anon;
grant execute on function "api"."flag_enabled"(text, uuid) to authenticated, service_role;

create or replace function "api"."flag_definitions"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."flag_definitions"() $$;
revoke execute on function "api"."flag_definitions"() from public, anon, authenticated;
grant execute on function "api"."flag_definitions"() to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:d27281a5b690ec467edc48a6fa33fe093610318898c8e143ab16095aa24f825b
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
-- better_supabase.flags is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."flags" add column if not exists "key" text constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$');
alter table "better_supabase"."flags" add column if not exists "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object'));
alter table "better_supabase"."flags" add column if not exists "description" text;
alter table "better_supabase"."flags" add column if not exists "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object');
alter table "better_supabase"."flags" add column if not exists "default_variant" text not null default 'off';
alter table "better_supabase"."flags" add column if not exists "enabled" boolean not null default true;
alter table "better_supabase"."flags" add column if not exists "archived" boolean not null default false;
alter table "better_supabase"."flags" add column if not exists "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array');
alter table "better_supabase"."flags" add column if not exists "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000);
alter table "better_supabase"."flags" add column if not exists "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array');
alter table "better_supabase"."flags" add column if not exists "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object');
alter table "better_supabase"."flags" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."flags" add column if not exists "updated_at" timestamptz not null default now();
create unique index if not exists "bsb_flags_key_key" on "better_supabase"."flags" ("key");
alter table "better_supabase"."flags" enable row level security;
grant all on "better_supabase"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
-- better_supabase.flag_overrides is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."flag_overrides" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."flag_overrides" add column if not exists "flag_key" text references "better_supabase"."flags" ("key") on delete cascade on update cascade;
alter table "better_supabase"."flag_overrides" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."flag_overrides" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."flag_overrides" add column if not exists "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."flag_overrides" add column if not exists "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200);
alter table "better_supabase"."flag_overrides" add column if not exists "variant" text;
alter table "better_supabase"."flag_overrides" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "flag_overrides_id_idx" on "better_supabase"."flag_overrides" ("id");
create unique index if not exists "bsb_flag_overrides_target_key" on "better_supabase"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key") nulls not distinct;
create index if not exists flag_overrides_tenant_idx on "better_supabase"."flag_overrides" ("tenant_id");
create index if not exists flag_overrides_user_idx on "better_supabase"."flag_overrides" ("user_id");
alter table "better_supabase"."flag_overrides" enable row level security;
grant all on "better_supabase"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
-- better_supabase.flag_revisions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."flag_revisions" add column if not exists "id" bigint generated always as identity;
alter table "better_supabase"."flag_revisions" add column if not exists "flag_key" text;
alter table "better_supabase"."flag_revisions" add column if not exists "revision" integer constraint bsb_flag_revisions_revision_check check ("revision" > 0);
alter table "better_supabase"."flag_revisions" add column if not exists "definition" jsonb constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object');
alter table "better_supabase"."flag_revisions" add column if not exists "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500);
alter table "better_supabase"."flag_revisions" add column if not exists "changed_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."flag_revisions" add column if not exists "changed_at" timestamptz not null default now();
create index if not exists "flag_revisions_id_idx" on "better_supabase"."flag_revisions" ("id");
create index if not exists flag_revisions_changed_by_idx on "better_supabase"."flag_revisions" ("changed_by");
alter table "better_supabase"."flag_revisions" enable row level security;
grant all on "better_supabase"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
-- better_supabase.flag_segments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."flag_segments" add column if not exists "name" text constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."flag_segments" add column if not exists "description" text;
alter table "better_supabase"."flag_segments" add column if not exists "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object');
alter table "better_supabase"."flag_segments" add column if not exists "updated_at" timestamptz not null default now();
create unique index if not exists "bsb_flag_segments_name_key" on "better_supabase"."flag_segments" ("name");
alter table "better_supabase"."flag_segments" enable row level security;
grant all on "better_supabase"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "better_supabase"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "better_supabase"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "better_supabase"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "better_supabase"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "better_supabase"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "better_supabase"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "better_supabase"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "better_supabase"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."tenant_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."tenant_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := '{}'::text[];
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "better_supabase"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "better_supabase"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "better_supabase"."flag_bucket"(flag."key", target) < "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "better_supabase"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "better_supabase"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("better_supabase"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "better_supabase"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "better_supabase"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "better_supabase"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "better_supabase"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."tenant_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."tenant_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "better_supabase"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "better_supabase"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage (with the access module) or the service role.
create or replace function "better_supabase"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "better_supabase"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "better_supabase"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "better_supabase"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."flags" x where x."key" = upsert_flag.key);
  insert into "better_supabase"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    better_supabase.as_column_type(coalesce(d ->> 'type', 'boolean'), (null::"better_supabase"."flags")."type"),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("better_supabase"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "better_supabase"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "better_supabase"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    null;
  else
    null;
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "better_supabase"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "better_supabase"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "better_supabase"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "better_supabase"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "better_supabase"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "better_supabase"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "better_supabase"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "better_supabase"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "better_supabase"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "better_supabase"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "better_supabase"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "better_supabase"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "better_supabase"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."tenant_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    null;
    return true;
  end if;
  insert into "better_supabase"."flag_overrides" ("flag_key", "tenant_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict ("flag_key", "tenant_id", "user_id", "context", "context_key") do update set "variant" = excluded."variant";
  null;
  return true;
end;
$$;

revoke execute on function "better_supabase"."list_flags"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "better_supabase"."delete_flag"(text) from public, anon;
revoke execute on function "better_supabase"."flag_history"(text) from public, anon;
revoke execute on function "better_supabase"."restore_flag"(text, integer) from public, anon;
revoke execute on function "better_supabase"."list_flag_segments"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "better_supabase"."delete_flag_segment"(text) from public, anon;
revoke execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_flags"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_history"(text) to authenticated, service_role;
grant execute on function "better_supabase"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "better_supabase"."list_flag_segments"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "better_supabase"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "better_supabase"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "better_supabase"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "better_supabase"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "better_supabase"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block flags@5 managed
-- @bsb-hash sha256:428d691df0a3ae23b271eaeb60dc015a47a27a3f9bc83d8121d6af69442d647d
-- Feature flags with variants, targeting rules over tenant, user, plan, role, custom contexts such as brand and shared segments, overrides, and a scheduled rollout in basis points split across weighted variants, bucketed by SHA-256. Every save records a revision you can restore. flag_enabled() goes in policies; createFlagsProvider() evaluates the same way for OpenFeature and the Flags SDK.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists pgcrypto with schema extensions;

-- Feature flags. variants maps a variant name to its value; rules is an
-- array of { variant, tenants?, users?, plans?, roles?, contexts? }, and the
-- first rule whose lists all contain the caller's value wins (contexts maps a
-- context name, such as brand, to its values). The TypeScript provider
-- evaluates the same way, so policies and the app agree. An archived flag
-- serves its default variant.
create table "better_supabase"."flags" (
  "key" text primary key constraint bsb_flags_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "type" text not null default 'boolean' constraint bsb_flags_type_check check ("type" in ('boolean', 'string', 'number', 'object')),
  "description" text,
  "variants" jsonb not null default '{"on": true, "off": false}'::jsonb constraint bsb_flags_variants_check check (jsonb_typeof("variants") = 'object'),
  "default_variant" text not null default 'off',
  "enabled" boolean not null default true,
  "archived" boolean not null default false,
  "rules" jsonb not null default '[]'::jsonb constraint bsb_flags_rules_check check (jsonb_typeof("rules") = 'array'),
  "rollout_bps" integer not null default 0 constraint bsb_flags_rollout_bps_check check ("rollout_bps" >= 0 and "rollout_bps" <= 10000),
  "rollout_variants" jsonb not null default '[]'::jsonb constraint bsb_flags_rollout_variants_check check (jsonb_typeof("rollout_variants") = 'array'),
  "rollout_schedule" jsonb constraint bsb_flags_rollout_schedule_check check ("rollout_schedule" is null or jsonb_typeof("rollout_schedule") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_flags_check check ("variants" ? "default_variant")
);
alter table "better_supabase"."flags" enable row level security;
revoke all on "better_supabase"."flags" from public, anon, authenticated;
grant all on "better_supabase"."flags" to service_role;

-- A variant for one tenant, one user or one value of a custom context (such
-- as brand acme). A user override beats a tenant one, and a tenant override
-- beats a context one.
create table "better_supabase"."flag_overrides" (
  "id" uuid primary key default gen_random_uuid(),
  "flag_key" text not null references "better_supabase"."flags" ("key") on delete cascade on update cascade,
  "org_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "context" text constraint bsb_flag_overrides_context_check check ("context" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "context_key" text constraint bsb_flag_overrides_context_key_check check (length("context_key") >= 1 and length("context_key") <= 200),
  "variant" text not null,
  "created_at" timestamptz not null default now(),
  constraint bsb_flag_overrides_target check (num_nonnulls("org_id", "user_id", "context") = 1 and ("context" is null) = ("context_key" is null)),
  constraint flag_overrides_key unique nulls not distinct ("flag_key", "org_id", "user_id", "context", "context_key")
);
create index flag_overrides_tenant_idx on "better_supabase"."flag_overrides" ("org_id");
create index flag_overrides_user_idx on "better_supabase"."flag_overrides" ("user_id");
alter table "better_supabase"."flag_overrides" enable row level security;
revoke all on "better_supabase"."flag_overrides" from public, anon, authenticated;
grant all on "better_supabase"."flag_overrides" to service_role;

-- Every state upsert_flag leaves, numbered per flag, so staff can see what
-- changed and restore it. A deleted flag keeps its revisions.
create table "better_supabase"."flag_revisions" (
  "id" bigint generated always as identity primary key,
  "flag_key" text not null,
  "revision" integer not null constraint bsb_flag_revisions_revision_check check ("revision" > 0),
  "definition" jsonb not null constraint bsb_flag_revisions_definition_check check (jsonb_typeof("definition") = 'object'),
  "message" text constraint bsb_flag_revisions_message_check check (length("message") <= 500),
  "changed_by" uuid references auth.users (id) on delete set null,
  "changed_at" timestamptz not null default now(),
  constraint flag_revisions_key unique ("flag_key", "revision")
);
create index flag_revisions_changed_by_idx on "better_supabase"."flag_revisions" ("changed_by");
alter table "better_supabase"."flag_revisions" enable row level security;
revoke all on "better_supabase"."flag_revisions" from public, anon, authenticated;
grant all on "better_supabase"."flag_revisions" to service_role;

-- Named audiences: rules is one condition, { tenants?, users?, plans?,
-- roles?, contexts? }, and a rule's segments list matches a caller in any of
-- them.
create table "better_supabase"."flag_segments" (
  "name" text primary key constraint bsb_flag_segments_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "description" text,
  "rules" jsonb not null default '{}'::jsonb constraint bsb_flag_segments_rules_check check (jsonb_typeof("rules") = 'object'),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."flag_segments" enable row level security;
revoke all on "better_supabase"."flag_segments" from public, anon, authenticated;
grant all on "better_supabase"."flag_segments" to service_role;

-- The rollout bucket of target for flag: the first 32 bits of
-- SHA-256(flag || '.' || target), modulo 10000, so 0 to 9999 basis points.
create or replace function "better_supabase"."flag_bucket"(flag text, target text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (('x' || substr(encode(extensions.digest(flag || '.' || target, 'sha256'), 'hex'), 1, 8))::bit(32)::bigint % 10000)::integer
$$;

-- Whether a rule's or a segment's condition matches: every list it sets must
-- contain the caller's value.
create or replace function "better_supabase"."flag_condition_matches"(condition jsonb, tenant text, member text, role text, plans text[], context_values jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (not condition ? 'tenants' or condition -> 'tenants' ? coalesce(tenant, ''))
    and (not condition ? 'users' or condition -> 'users' ? coalesce(member, ''))
    and (not condition ? 'roles' or condition -> 'roles' ? coalesce(role, ''))
    and (not condition ? 'plans' or condition -> 'plans' ?| coalesce(plans, '{}'))
    and (not condition ? 'contexts' or not exists (
      select 1 from jsonb_each(condition -> 'contexts') c(name, keys)
      where not (c.keys ? coalesce(context_values ->> c.name, ''))
    ))
$$;

-- The rollout share at a time, in basis points (10000 is 100 percent): bps
-- without a schedule; with one, 0 before startAt, then each step's bps for its
-- durationSeconds, then finalBps (default the last step's). rolloutBpsAt() in
-- TypeScript computes the same number.

create or replace function "better_supabase"."flag_rollout_bps"(bps integer, schedule jsonb, at timestamptz default now())
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  start timestamptz;
  elapsed numeric;
  step jsonb;
begin
  if schedule is null or jsonb_typeof(schedule) <> 'object' then
    return bps;
  end if;
  begin
    start := (schedule ->> 'startAt')::timestamptz;
  exception when others then
    return 0;
  end;
  if start is null or at < start then
    return 0;
  end if;
  elapsed := extract(epoch from at - start);
  for step in select * from jsonb_array_elements(case when jsonb_typeof(schedule -> 'steps') = 'array' then schedule -> 'steps' else '[]'::jsonb end) loop
    if elapsed < coalesce((step ->> 'durationSeconds')::numeric, 0) then
      return coalesce((step ->> 'bps')::integer, 0);
    end if;
    elapsed := elapsed - coalesce((step ->> 'durationSeconds')::numeric, 0);
  end loop;
  return coalesce((schedule ->> 'finalBps')::integer, (schedule -> 'steps' -> -1 ->> 'bps')::integer, 0);
end;
$$;

-- { value, variant, reason } of flag for a tenant and a user, or null for
-- an unknown flag. contexts holds custom context values, such as
-- {"brand": "acme"}; a declared context it leaves out is read from the
-- tenant. Reasons follow OpenFeature: DISABLED, TARGETING_MATCH, SPLIT,
-- DEFAULT, and ERROR with an errorCode and errorMessage and the default
-- variant's value: TARGETING_KEY_MISSING when a rollout has neither a member
-- nor a tenant to bucket, GENERAL when an override, rule or split names a
-- variant the flag doesn't have.

create or replace function "better_supabase"."flag_evaluation"(key text, tenant uuid default null, member uuid default auth.uid(), contexts jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  flag "better_supabase"."flags";
  chosen text;
  reason text := 'DEFAULT';
  rule jsonb;
  role text;
  tenant_plans text[];
  target text := coalesce(member::text, tenant::text);
  context_values jsonb := case when jsonb_typeof(contexts) = 'object' then contexts else '{}'::jsonb end;
  segment_rules jsonb := '{}'::jsonb;
  conditions jsonb;
begin
  select * into flag from "better_supabase"."flags" x where x."key" = flag_evaluation.key;
  if flag."key" is null then
    return null;
  end if;
  if not flag."enabled" or flag."archived" then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'DISABLED');
  end if;
  if flag."rules" @? '$[*].segments' then
    select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb) into segment_rules
    from "better_supabase"."flag_segments" g
    where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(flag."rules") e where jsonb_typeof(e.value -> 'segments') = 'array');
  end if;
  -- The rules and the segments they name, for the lookups below.
  conditions := flag."rules" || coalesce((select jsonb_agg(v) from jsonb_each(segment_rules) as e(k, v)), '[]'::jsonb);
  select x."variant" into chosen from "better_supabase"."flag_overrides" x
  where x."flag_key" = flag."key"
    and ((member is not null and x."user_id" = member)
      or (tenant is not null and x."org_id" = tenant)
      or (x."context" is not null and x."context_key" = context_values ->> x."context"))
  order by (x."user_id" is not null) desc, (x."org_id" is not null) desc,
    array_position(array[]::text[], x."context") nulls last, x."context"
  limit 1;
  if chosen is not null then
    reason := 'TARGETING_MATCH';
  else
    -- The role and plan lookups run only for flags with rules that read them.
    if tenant is not null and conditions @? '$[*].roles' then
      role := better_supabase.organization_member_role(tenant, member);
    end if;
    if tenant is not null and conditions @? '$[*].plans' then
      tenant_plans := '{}'::text[];
    end if;
    for rule in select * from jsonb_array_elements(flag."rules") loop
      if "better_supabase"."flag_condition_matches"(rule, tenant::text, member::text, role, tenant_plans, context_values)
        and (not rule ? 'segments' or exists (
          select 1 from jsonb_array_elements_text(case when jsonb_typeof(rule -> 'segments') = 'array' then rule -> 'segments' else '[]'::jsonb end) n(name)
          where segment_rules ? n.name
            and "better_supabase"."flag_condition_matches"(segment_rules -> n.name, tenant::text, member::text, role, tenant_plans, context_values)
        ))
      then
        chosen := rule ->> 'variant';
        reason := 'TARGETING_MATCH';
        exit;
      end if;
    end loop;
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is null
    and "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) > 0 then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'TARGETING_KEY_MISSING', 'errorMessage', 'the rollout needs a member or a tenant to bucket');
  end if;
  if chosen is null and jsonb_array_length(flag."rollout_variants") > 0 and target is not null
    and "better_supabase"."flag_bucket"(flag."key", target) < "better_supabase"."flag_rollout_bps"(flag."rollout_bps", flag."rollout_schedule", now()) then
    -- A second bucket, so growing the rollout never moves a target between
    -- variants.
    select w.split ->> 'variant' into chosen
    from (
      select e.split, e.i, sum(coalesce((e.split ->> 'weightBps')::integer, 0)) over (order by e.i) as edge
      from jsonb_array_elements(flag."rollout_variants") with ordinality as e(split, i)
    ) w
    where "better_supabase"."flag_bucket"(flag."key" || '/split', target) < w.edge
    order by w.i
    limit 1;
    reason := 'SPLIT';
  end if;
  if chosen is not null and not flag."variants" ? chosen then
    return jsonb_build_object('value', flag."variants" -> flag."default_variant", 'variant', flag."default_variant", 'reason', 'ERROR',
      'errorCode', 'GENERAL', 'errorMessage', format('the flag names the unknown variant %s', chosen));
  end if;
  if chosen is null then
    chosen := flag."default_variant";
    reason := 'DEFAULT';
  end if;
  return jsonb_build_object('value', flag."variants" -> chosen, 'variant', chosen, 'reason', reason);
end;
$$;

-- For policies on one row (tenant_ids_with_flag is the form for many rows):
--   using (better_supabase.flag_enabled('new_editor', organization_id))
create or replace function "better_supabase"."flag_enabled"(key text, tenant uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(("better_supabase"."flag_evaluation"(key, tenant) -> 'value') = 'true'::jsonb, false)
$$;

-- The caller's tenants where key is on. In a policy this evaluates the flag
-- once per tenant instead of once per row:
--   using (organization_id = any(array(select better_supabase.tenant_ids_with_flag('new_editor'))))
create or replace function "better_supabase"."tenant_ids_with_flag"(key text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id from better_supabase.member_organization_ids() as t(id)
  where "better_supabase"."flag_enabled"(tenant_ids_with_flag.key, t.id)
$$;

-- Every flag with its overrides, for the TypeScript provider's cache. The
-- overrides come in the order flag_evaluation tries them.
create or replace function "better_supabase"."flag_definitions"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', x."key",
    'type', x."type",
    'description', x."description",
    'variants', x."variants",
    'default_variant', x."default_variant",
    'enabled', x."enabled",
    'archived', x."archived",
    'rules', x."rules",
    'rollout_bps', x."rollout_bps",
    'rollout_variants', x."rollout_variants",
    'rollout_schedule', x."rollout_schedule",
    'segments', case when x."rules" @? '$[*].segments' then (
      select coalesce(jsonb_object_agg(g."name", g."rules"), '{}'::jsonb)
      from "better_supabase"."flag_segments" g
      where g."name" in (select jsonb_array_elements_text(e.value -> 'segments') from jsonb_array_elements(x."rules") e where jsonb_typeof(e.value -> 'segments') = 'array')
    ) else '{}'::jsonb end,
    'created_at', x."created_at",
    'updated_at', x."updated_at",
    'overrides', coalesce((
      select jsonb_agg(jsonb_build_object('organization_id', v."org_id", 'user_id', v."user_id", 'context', v."context", 'context_key', v."context_key", 'variant', v."variant")
        order by (v."user_id" is not null) desc, (v."org_id" is not null) desc,
          array_position(array[]::text[], v."context") nulls last, v."context")
      from "better_supabase"."flag_overrides" v where v."flag_key" = x."key"
    ), '[]'::jsonb)
  ) order by x."key"), '[]'::jsonb)
  from "better_supabase"."flags" x
$$;

-- Staff management, for an admin page over the Data API: platform staff with
-- flags.manage (with the access module) or the service role.
create or replace function "better_supabase"."list_flags"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return "better_supabase"."flag_definitions"();
end;
$$;

-- Creates or updates a flag from definition: type, description, variants,
-- default_variant, enabled, archived, rules, rollout_bps (basis points,
-- 10000 is 100 percent), rollout_variants ([{ variant, weightBps }]),
-- rollout_schedule ({ startAt, steps: [{ bps, durationSeconds }], finalBps })
-- and fields
-- (the extra columns by name); missing keys keep their value (or the default
-- for a new flag). Each save records a revision with message.

create or replace function "better_supabase"."upsert_flag"(key text, definition jsonb, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  d jsonb := coalesce(definition, '{}');
  saved jsonb;
  v_inserted boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if d ? 'rollout_variants' and jsonb_typeof(d -> 'rollout_variants') = 'array' and exists (
    select 1 from jsonb_array_elements(d -> 'rollout_variants') e
    where jsonb_typeof(e.value) <> 'object' or not (coalesce(d -> 'variants', (select x."variants" from "better_supabase"."flags" x where x."key" = upsert_flag.key), '{"on": true, "off": false}'::jsonb) ? (e.value ->> 'variant'))
      or case when coalesce(e.value ->> 'weightBps', '') ~ '^[0-9]{1,5}$' then (e.value ->> 'weightBps')::integer > 10000 else true end
  ) then
    raise exception 'Each rollout variant needs a known variant and a weightBps from 0 to 10000' using errcode = '22023', hint = 'FLAGS_ROLLOUT_VARIANTS';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."flags" x where x."key" = upsert_flag.key);
  insert into "better_supabase"."flags" as x ("key", "type", "description", "variants", "default_variant", "enabled", "archived", "rules", "rollout_bps", "rollout_variants", "rollout_schedule")
  values (
    upsert_flag.key,
    coalesce(d ->> 'type', 'boolean'),
    d ->> 'description',
    coalesce(d -> 'variants', '{"on": true, "off": false}'::jsonb),
    coalesce(d ->> 'default_variant', 'off'),
    coalesce((d ->> 'enabled')::boolean, true),
    coalesce((d ->> 'archived')::boolean, false),
    coalesce(d -> 'rules', '[]'::jsonb),
    coalesce((d ->> 'rollout_bps')::integer, 0),
    coalesce(d -> 'rollout_variants', '[]'::jsonb),
    nullif(d -> 'rollout_schedule', 'null'::jsonb)
  )
  on conflict ("key") do update set
    "type" = case when d ? 'type' then excluded."type" else x."type" end,
    "description" = case when d ? 'description' then excluded."description" else x."description" end,
    "variants" = case when d ? 'variants' then excluded."variants" else x."variants" end,
    "default_variant" = case when d ? 'default_variant' then excluded."default_variant" else x."default_variant" end,
    "enabled" = case when d ? 'enabled' then excluded."enabled" else x."enabled" end,
    "archived" = case when d ? 'archived' then excluded."archived" else x."archived" end,
    "rules" = case when d ? 'rules' then excluded."rules" else x."rules" end,
    "rollout_bps" = case when d ? 'rollout_bps' then excluded."rollout_bps" else x."rollout_bps" end,
    "rollout_variants" = case when d ? 'rollout_variants' then excluded."rollout_variants" else x."rollout_variants" end,
    "rollout_schedule" = case when d ? 'rollout_schedule' then excluded."rollout_schedule" else x."rollout_schedule" end,
    "updated_at" = now();
  saved := (select v from jsonb_array_elements("better_supabase"."flag_definitions"()) v where v ->> 'key' = upsert_flag.key);
  insert into "better_supabase"."flag_revisions" ("flag_key", "revision", "definition", "message", "changed_by")
  values (
    upsert_flag.key,
    coalesce((select max(h."revision") from "better_supabase"."flag_revisions" h where h."flag_key" = upsert_flag.key), 0) + 1,
    saved - 'overrides' - 'segments',
    upsert_flag.message,
    (select u.id from auth.users u where u.id = auth.uid())
  );
  if v_inserted then
    null;
  else
    null;
  end if;
  return saved;
end;
$$;

-- The revisions of a flag, newest first.
create or replace function "better_supabase"."flag_history"(key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('revision', h."revision", 'definition', h."definition", 'message', h."message", 'changed_by', h."changed_by", 'changed_at', h."changed_at") order by h."revision" desc)
    from "better_supabase"."flag_revisions" h where h."flag_key" = flag_history.key
  ), '[]'::jsonb);
end;
$$;

-- Saves a revision again as a new one, recreating a deleted flag; null when
-- the revision doesn't exist. Overrides are not part of a revision.
create or replace function "better_supabase"."restore_flag"(key text, revision integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  select h."definition" into stored from "better_supabase"."flag_revisions" h
  where h."flag_key" = restore_flag.key and h."revision" = restore_flag.revision;
  if stored is null then
    return null;
  end if;
  return "better_supabase"."upsert_flag"(restore_flag.key, stored - 'key' - 'created_at' - 'updated_at', 'Restored revision ' || restore_flag.revision);
end;
$$;

create or replace function "better_supabase"."list_flag_segments"()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', g."name", 'description', g."description", 'rules', g."rules") order by g."name")
    from "better_supabase"."flag_segments" g
  ), '[]'::jsonb);
end;
$$;

-- Creates or replaces a segment; rules naming it see the change at once.
create or replace function "better_supabase"."upsert_flag_segment"(name text, description text, rules jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  insert into "better_supabase"."flag_segments" as g ("name", "description", "rules")
  values (upsert_flag_segment.name, upsert_flag_segment.description, coalesce(upsert_flag_segment.rules, '{}'::jsonb))
  on conflict ("name") do update set
    "description" = excluded."description",
    "rules" = excluded."rules",
    "updated_at" = now();
  return jsonb_build_object('name', upsert_flag_segment.name, 'description', upsert_flag_segment.description, 'rules', coalesce(upsert_flag_segment.rules, '{}'::jsonb));
end;
$$;

create or replace function "better_supabase"."delete_flag_segment"(name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flag_segments" g where g."name" = delete_flag_segment.name;
  return found;
end;
$$;

create or replace function "better_supabase"."delete_flag"(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  delete from "better_supabase"."flags" x where x."key" = delete_flag.key;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;

-- Sets the variant of flag for one tenant, one user, or one context value
-- (context and context_key together); pass exactly one target. A null
-- variant removes the override. Returns whether a row changed.

create or replace function "better_supabase"."set_flag_override"(key text, variant text, tenant uuid default null, member uuid default null, context text default null, context_key text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Not allowed to manage feature flags' using errcode = '42501', hint = 'FLAGS_FORBIDDEN';
  end if;
  if num_nonnulls(tenant, member, context) <> 1 or (context is null) <> (context_key is null) then
    raise exception 'Pass one target: a tenant, a member, or a context with its key' using errcode = '22023', hint = 'FLAGS_OVERRIDE_TARGET';
  end if;
  if variant is null then
    delete from "better_supabase"."flag_overrides" v
    where v."flag_key" = set_flag_override.key
      and v."org_id" is not distinct from set_flag_override.tenant
      and v."user_id" is not distinct from set_flag_override.member
      and v."context" is not distinct from set_flag_override.context
      and v."context_key" is not distinct from set_flag_override.context_key;
    if not found then
      return false;
    end if;
    null;
    return true;
  end if;
  insert into "better_supabase"."flag_overrides" ("flag_key", "org_id", "user_id", "context", "context_key", "variant")
  values (set_flag_override.key, set_flag_override.tenant, set_flag_override.member, set_flag_override.context, set_flag_override.context_key, set_flag_override.variant)
  on conflict on constraint flag_overrides_key do update set "variant" = excluded."variant";
  null;
  return true;
end;
$$;

revoke execute on function "better_supabase"."list_flags"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag"(text, jsonb, text) from public, anon;
revoke execute on function "better_supabase"."delete_flag"(text) from public, anon;
revoke execute on function "better_supabase"."flag_history"(text) from public, anon;
revoke execute on function "better_supabase"."restore_flag"(text, integer) from public, anon;
revoke execute on function "better_supabase"."list_flag_segments"() from public, anon;
revoke execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) from public, anon;
revoke execute on function "better_supabase"."delete_flag_segment"(text) from public, anon;
revoke execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_flags"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag"(text, jsonb, text) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_history"(text) to authenticated, service_role;
grant execute on function "better_supabase"."restore_flag"(text, integer) to authenticated, service_role;
grant execute on function "better_supabase"."list_flag_segments"() to authenticated, service_role;
grant execute on function "better_supabase"."upsert_flag_segment"(text, text, jsonb) to authenticated, service_role;
grant execute on function "better_supabase"."delete_flag_segment"(text) to authenticated, service_role;
grant execute on function "better_supabase"."set_flag_override"(text, text, uuid, uuid, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_condition_matches"(jsonb, text, text, text, text[], jsonb) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_rollout_bps"(integer, jsonb, timestamptz) to anon, authenticated, service_role;
revoke execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function "better_supabase"."flag_enabled"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."flag_definitions"() from public, anon, authenticated;
revoke execute on function "better_supabase"."tenant_ids_with_flag"(text) from public, anon;
grant execute on function "better_supabase"."tenant_ids_with_flag"(text) to authenticated, service_role;
grant execute on function "better_supabase"."flag_bucket"(text, text) to anon, authenticated, service_role;
grant execute on function "better_supabase"."flag_evaluation"(text, uuid, uuid, jsonb) to service_role;
grant execute on function "better_supabase"."flag_enabled"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."flag_definitions"() to service_role;

create trigger bsb_updated_at before update on "better_supabase"."flags"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."flag_segments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_032_flags.sql
-- better-supabase module: flags
-- @bsb-block-data flags
-- @bsb-hash sha256:993d24ff1530d4a23aeef56626628708d6ad1178c06d26132de94319b7a1a50e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgcrypto" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
