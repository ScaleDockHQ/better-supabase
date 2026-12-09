SET local check_function_bodies = off;

-- A pull is keyed by tenant, source and connection key. The new column has a
-- constant default, so existing rows take '' without a table rewrite.
ALTER TABLE "better_supabase"."import_pulls"
  ADD COLUMN "connection_key" text NOT NULL DEFAULT ''::text;

-- The primary key moves to the three columns in one statement, so no caller
-- ever sees the table without one. It holds an access exclusive lock while the
-- index builds; the table has one row per pull, so the build is short.
ALTER TABLE "better_supabase"."import_pulls"
  -- squawk-ignore ban-drop-constraint
  DROP CONSTRAINT "import_pulls_pkey",
  -- squawk-ignore adding-serial-primary-key-field
  ADD CONSTRAINT "import_pulls_pkey" PRIMARY KEY (tenant_id, source, connection_key);

-- The pull functions gain trailing key (and run) arguments with defaults; the
-- old argument lists would make calls ambiguous, so each is dropped and created
-- again below with the same grants. Calls with the old arguments keep working.
-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb);

-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."claim_import_pull"(uuid, text, integer);

-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone);

-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."claim_import_pull"(uuid, text, integer);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone);

CREATE OR REPLACE FUNCTION api.advance_import_pull (
  tenant uuid,
  source text,
  claim  uuid,
  cursor jsonb,
  stage  jsonb DEFAULT NULL::jsonb,
  key    text  DEFAULT ''::text,
  run    uuid  DEFAULT NULL::uuid
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."advance_import_pull"($1, $2, $3, $4, $5, $6, $7) $function$;

CREATE OR REPLACE FUNCTION api.claim_import_pull (
  tenant uuid,
  source text,
  lease  integer DEFAULT 300,
  key    text    DEFAULT ''::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."claim_import_pull"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.complete_import_pull (
  tenant      uuid,
  source      text,
  claim       uuid,
  cursor      jsonb                    DEFAULT NULL::jsonb,
  next_due_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  key         text                     DEFAULT ''::text,
  run         uuid                     DEFAULT NULL::uuid
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."complete_import_pull"($1, $2, $3, $4, $5, $6, $7) $function$;

CREATE OR REPLACE FUNCTION api.delete_import_pull (
  tenant uuid,
  source text,
  key    text DEFAULT ''::text
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."delete_import_pull"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.fail_import_pull (
  tenant   uuid,
  source   text,
  claim    uuid,
  message  text,
  retry_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  key      text                     DEFAULT ''::text
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."fail_import_pull"($1, $2, $3, $4, $5, $6) $function$;

CREATE OR REPLACE FUNCTION better_supabase.advance_import_pull (
  tenant uuid,
  source text,
  claim  uuid,
  cursor jsonb,
  stage  jsonb DEFAULT NULL::jsonb,
  key    text  DEFAULT ''::text,
  run    uuid  DEFAULT NULL::uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_run uuid;
  v_stored boolean := true;
begin
  perform 1 from "better_supabase"."import_pulls" x where x."tenant_id" = advance_import_pull.tenant and x."source" = advance_import_pull.source and x."connection_key" = coalesce(advance_import_pull.key, '')
    and x."claim" = advance_import_pull.claim and x."status" = 'running' and x."lease_expires_at" > now() for update;
  if not found then
    raise exception 'the pull is not claimed with this claim, or its lease ran out' using errcode = 'PT409', hint = 'IMPORT_PULL_NOT_HELD';
  end if;
  if advance_import_pull.stage is not null then
    if jsonb_typeof(advance_import_pull.stage) <> 'object' or nullif(advance_import_pull.stage ->> 'run', '') is null
      or nullif(advance_import_pull.stage ->> 'entity', '') is null or jsonb_typeof(advance_import_pull.stage -> 'chunk') <> 'number' then
      raise exception 'a stage is { run, entity, chunk, items }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_run := (advance_import_pull.stage ->> 'run')::uuid;
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = v_run and r."tenant_id" = advance_import_pull.tenant) then
      raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
    end if;
    -- A page belongs to a run of the same source, so its keys map to the
    -- records that source imported.
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = v_run and r."source" = advance_import_pull.source) then
      raise exception 'the staged run imports another source than the pull' using errcode = '22023', hint = 'IMPORT_PULL_SOURCE_MISMATCH';
    end if;
    if advance_import_pull.run is not null and advance_import_pull.run <> v_run then
      raise exception 'run and the stage''s run differ' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_stored := "better_supabase"."store_import_chunk"(v_run, advance_import_pull.stage ->> 'entity', (advance_import_pull.stage ->> 'chunk')::integer, advance_import_pull.stage -> 'items');
  elsif advance_import_pull.run is not null then
    
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = advance_import_pull.run and r."tenant_id" = advance_import_pull.tenant) then
      raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
    end if;
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = advance_import_pull.run and r."source" = advance_import_pull.source) then
      raise exception 'the run imports another source than the pull' using errcode = '22023', hint = 'IMPORT_PULL_SOURCE_MISMATCH';
    end if;
    v_run := advance_import_pull.run;
  end if;
  update "better_supabase"."import_pulls" x set "cursor" = advance_import_pull.cursor, "run_id" = coalesce(v_run, x."run_id"),
    "lease_expires_at" = now() + make_interval(secs => x."lease_seconds"), "updated_at" = now()
  where x."tenant_id" = advance_import_pull.tenant and x."source" = advance_import_pull.source and x."connection_key" = coalesce(advance_import_pull.key, '')
    and x."claim" = advance_import_pull.claim and x."status" = 'running' and x."lease_expires_at" > now();
  return v_stored;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.claim_import_pull (
  tenant uuid,
  source text,
  lease  integer DEFAULT 300,
  key    text    DEFAULT ''::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."import_pulls";
begin
  if coalesce(claim_import_pull.source, '') = '' or coalesce(claim_import_pull.lease, 0) not between 1 and 3600 then
    raise exception 'a pull needs a source and a lease of 1 to 3600 seconds' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if length(coalesce(claim_import_pull.key, '')) > 200 then
    raise exception 'a pull key has at most 200 characters' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_pulls" ("tenant_id", "source", "connection_key")
  values (claim_import_pull.tenant, claim_import_pull.source, coalesce(claim_import_pull.key, ''))
  on conflict ("tenant_id", "source", "connection_key") do nothing;
  update "better_supabase"."import_pulls" x set "status" = 'running', "claim" = gen_random_uuid(),
    "lease_seconds" = claim_import_pull.lease,
    "lease_expires_at" = now() + make_interval(secs => claim_import_pull.lease), "updated_at" = now()
  where x."tenant_id" = claim_import_pull.tenant and x."source" = claim_import_pull.source
    and x."connection_key" = coalesce(claim_import_pull.key, '')
    and (x."status" <> 'running' or x."lease_expires_at" is null or x."lease_expires_at" <= now())
  returning x.* into v_row;
  if v_row."claim" is null then
    return null;
  end if;
  return jsonb_build_object('claim', v_row."claim", 'cursor', v_row."cursor", 'runId', v_row."run_id",
    'lastSuccessAt', v_row."last_success_at", 'failures', v_row."failures");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.complete_import_pull (
  tenant      uuid,
  source      text,
  claim       uuid,
  cursor      jsonb                    DEFAULT NULL::jsonb,
  next_due_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  key         text                     DEFAULT ''::text,
  run         uuid                     DEFAULT NULL::uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_failed boolean;
begin
  select x."last_error" is not null or x."failures" > 0 into v_failed
  from "better_supabase"."import_pulls" x where x."tenant_id" = complete_import_pull.tenant and x."source" = complete_import_pull.source and x."connection_key" = coalesce(complete_import_pull.key, '')
    and x."claim" = complete_import_pull.claim and x."status" = 'running' and x."lease_expires_at" > now() for update;
  if not found then
    raise exception 'the pull is not claimed with this claim, or its lease ran out' using errcode = 'PT409', hint = 'IMPORT_PULL_NOT_HELD';
  end if;
  if complete_import_pull.run is not null then
    
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = complete_import_pull.run and r."tenant_id" = complete_import_pull.tenant) then
      raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
    end if;
    if not exists (select 1 from "better_supabase"."import_runs" r where r."id" = complete_import_pull.run and r."source" = complete_import_pull.source) then
      raise exception 'the run imports another source than the pull' using errcode = '22023', hint = 'IMPORT_PULL_SOURCE_MISMATCH';
    end if;
  end if;
  update "better_supabase"."import_pulls" x set "run_id" = coalesce(complete_import_pull.run, x."run_id"), "status" = 'idle', "claim" = null, "lease_expires_at" = null,
    "cursor" = coalesce(complete_import_pull.cursor, x."cursor"), "last_success_at" = now(),
    "last_error" = null, "last_error_at" = null, "failures" = 0,
    "next_due_at" = complete_import_pull.next_due_at, "updated_at" = now()
  where x."tenant_id" = complete_import_pull.tenant and x."source" = complete_import_pull.source and x."connection_key" = coalesce(complete_import_pull.key, '')
    and x."claim" = complete_import_pull.claim and x."status" = 'running' and x."lease_expires_at" > now();
  if v_failed then
    perform better_supabase.audit_event(
    event_type => 'import_pull.recovered',
    category => 'integration',
    target_type => 'import_pull',
    record_id => complete_import_pull.source || ':' || coalesce(complete_import_pull.key, ''),
    target_label => complete_import_pull.source,
    summary => 'pull recovered',
    tenant => (complete_import_pull.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', complete_import_pull.tenant, 'name', complete_import_pull.source, 'id', coalesce(complete_import_pull.key, ''), 'error', null),
    actor_kind => 'integration'
  );
  end if;
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.delete_import_pull (
  tenant uuid,
  source text,
  key    text DEFAULT ''::text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  delete from "better_supabase"."import_pulls" x
  where x."tenant_id" = delete_import_pull.tenant and x."source" = delete_import_pull.source
    and x."connection_key" = coalesce(delete_import_pull.key, '');
  if not found then
    return false;
  end if;
  perform better_supabase.audit_event(
    event_type => 'import_pull.deleted',
    category => 'integration',
    target_type => 'import_pull',
    record_id => delete_import_pull.source || ':' || coalesce(delete_import_pull.key, ''),
    target_label => delete_import_pull.source,
    summary => 'pull deleted',
    tenant => (delete_import_pull.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', delete_import_pull.tenant, 'name', delete_import_pull.source, 'id', coalesce(delete_import_pull.key, ''), 'error', null),
    actor_kind => 'integration'
  );
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.due_import_pulls (
  row_limit integer DEFAULT 100
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', d."tenant_id", 'source', d."source", 'key', d."connection_key",
    'nextDueAt', d."next_due_at", 'failures', d."failures") order by d."next_due_at", d."tenant_id", d."source", d."connection_key"), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."import_pulls" x
    where x."next_due_at" is not null and x."next_due_at" <= now()
      and (x."status" <> 'running' or x."lease_expires_at" is null or x."lease_expires_at" <= now())
    order by x."next_due_at", x."tenant_id", x."source", x."connection_key"
    limit least(greatest(coalesce(due_import_pulls.row_limit, 100), 1), 1000)
  ) d
$function$;

CREATE OR REPLACE FUNCTION better_supabase.fail_import_pull (
  tenant   uuid,
  source   text,
  claim    uuid,
  message  text,
  retry_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  key      text                     DEFAULT ''::text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  update "better_supabase"."import_pulls" x set "status" = 'failed', "claim" = null, "lease_expires_at" = null,
    "last_error" = left(coalesce(fail_import_pull.message, ''), 2000), "last_error_at" = now(),
    "failures" = x."failures" + 1, "next_due_at" = fail_import_pull.retry_at, "updated_at" = now()
  where x."tenant_id" = fail_import_pull.tenant and x."source" = fail_import_pull.source and x."connection_key" = coalesce(fail_import_pull.key, '')
    and x."claim" = fail_import_pull.claim and x."status" = 'running' and x."lease_expires_at" > now();
  if not found then
    raise exception 'the pull is not claimed with this claim, or its lease ran out' using errcode = 'PT409', hint = 'IMPORT_PULL_NOT_HELD';
  end if;
  perform better_supabase.audit_event(
    event_type => 'import_pull.failed',
    category => 'integration',
    target_type => 'import_pull',
    record_id => fail_import_pull.source || ':' || coalesce(fail_import_pull.key, ''),
    target_label => fail_import_pull.source,
    summary => 'pull failed',
    tenant => (fail_import_pull.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', fail_import_pull.tenant, 'name', fail_import_pull.source, 'id', coalesce(fail_import_pull.key, ''), 'error', left(coalesce(fail_import_pull.message, ''), 2000)),
    actor_kind => 'integration'
  );
  return true;
end;
$function$;

REVOKE ALL ON FUNCTION "api"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb, text, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."claim_import_pull"(uuid, text, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."claim_import_pull"(uuid, text, integer, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone, text, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."delete_import_pull"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."delete_import_pull"(uuid, text, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."advance_import_pull"(uuid, text, uuid, jsonb, jsonb, text, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."claim_import_pull"(uuid, text, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."claim_import_pull"(uuid, text, integer, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."complete_import_pull"(uuid, text, uuid, jsonb, timestamp WITH time zone, text, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."delete_import_pull"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."delete_import_pull"(uuid, text, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."fail_import_pull"(uuid, text, uuid, text, timestamp WITH time zone, text) TO "service_role";
