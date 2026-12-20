-- better-supabase module: field-access
-- @bsb-block field-access@1 managed
-- @bsb-hash sha256:debae684a1e18d912796c212a020650aea1a5e559c4ae2242674e13f42edffb2
-- Columns of a record type that only callers with a permission read or write: a masked read view with the caller's decisions per field, and a trigger that refuses a write to a guarded column.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Field access: columns of a record type that only callers with a permission
-- read or write. Reads go through a masked view, writes through a trigger.
create or replace function "better_supabase"."field_mask_patch" (
  subject_type text,
  tenant       uuid
)
  returns jsonb
  language sql
  stable
  set search_path = ''
  as $$
  select '{}'::jsonb
$$;

revoke execute on function "better_supabase"."field_mask_patch"(text, uuid) from public, anon;

grant execute
  on function "better_supabase"."field_mask_patch"(text, uuid)
  to authenticated, service_role;

-- The guarded columns of a record type with what the caller may do in a tenant:
-- { "<column>": { "read": boolean, "write": boolean } }.
create or replace function "better_supabase"."field_permissions" (
  tenant       uuid,
  subject_type text
)
  returns jsonb
  language plpgsql
  stable
  set search_path = ''
  as $$
declare
  v_map jsonb;
begin
  v_map := null::jsonb;
  if v_map is null then
    raise exception 'No field access is declared for this record type' using errcode = '22023', hint = 'FIELD_ACCESS_TYPE_UNKNOWN';
  end if;
  return v_map;
end;
$$;

revoke execute on function "better_supabase"."field_permissions"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."field_permissions"(uuid, text)
  to authenticated, service_role;

-- Every column of a row with the caller's decisions: columns the type does not
-- guard are readable and writable, as far as the row's policies allow.
create or replace function "better_supabase"."field_access_map" (
  subject_type text,
  tenant       uuid,
  row_data     jsonb
)
  returns jsonb
  language sql
  stable
  set search_path = ''
  as $$
  select coalesce((
    select jsonb_object_agg(k, '{"read": true, "write": true}'::jsonb)
    from jsonb_object_keys(field_access_map.row_data) as k
  ), '{}'::jsonb) || coalesce(null::jsonb, '{}'::jsonb)
$$;

revoke execute on function "better_supabase"."field_access_map"(text, uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."field_access_map"(text, uuid, jsonb)
  to authenticated, service_role;

-- One record as the caller may see it: { record, fields }, or null when the
-- table's policies hide it. Runs with the caller's rights.
create or replace function "better_supabase"."masked_record" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  set search_path = ''
  as $$
declare
  v_row jsonb;
begin
  
  raise exception 'No field access is declared for this record type' using errcode = '22023', hint = 'FIELD_ACCESS_TYPE_UNKNOWN';
end;
$$;

revoke execute on function "better_supabase"."masked_record"(text, text) from public, anon;

grant execute
  on function "better_supabase"."masked_record"(text, text)
  to authenticated, service_role;

-- The declared rules, for a UI that explains why a column is hidden.
create or replace function "better_supabase"."field_access_rules"()
  returns jsonb
  language sql
  stable
  set search_path = ''
  as $$
  select '[]'::jsonb
$$;

revoke execute on function "better_supabase"."field_access_rules"() from public, anon;

grant execute on function "better_supabase"."field_access_rules"() to authenticated, service_role;

-- blocks.field-access.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."field_permissions" (
  tenant       uuid,
  subject_type text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."field_permissions"($1, $2) $$;

revoke execute on function "api"."field_permissions"(uuid, text) from public, anon;

grant execute on function "api"."field_permissions"(uuid, text) to authenticated, service_role;

create or replace function "api"."masked_record" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."masked_record"($1, $2) $$;

revoke execute on function "api"."masked_record"(text, text) from public, anon;

grant execute on function "api"."masked_record"(text, text) to authenticated, service_role;

create or replace function "api"."field_access_rules"()
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."field_access_rules"() $$;

revoke execute on function "api"."field_access_rules"() from public, anon;

grant execute on function "api"."field_access_rules"() to authenticated, service_role;
