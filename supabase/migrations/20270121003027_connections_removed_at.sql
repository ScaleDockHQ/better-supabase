SET local check_function_bodies = off;

-- Soft delete is archived_at in better_supabase; this column records when the
-- provider deleted the external item, so it keeps its data under a new name.
-- The connections block is not released yet, so no client reads the old name.
ALTER TABLE "better_supabase"."connection_mappings"
  -- squawk-ignore renaming-column
  RENAME COLUMN "deleted_at" TO "removed_at";

CREATE OR REPLACE FUNCTION better_supabase.changed_connection_mappings (
  connection_id uuid,
  resource      text,
  items         jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.find_connection_mappings (
  connection_id uuid,
  resource      text,
  external_ids  text[]
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = find_connection_mappings.connection_id
    and x."resource" = coalesce(find_connection_mappings.resource, '')
    and x."external_id" = any(find_connection_mappings.external_ids)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.stale_connection_mappings (
  connection_id uuid,
  resource      text,
  seen_before   timestamp with time zone
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', x."external_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'etag', x."etag", 'lastSeenAt', x."last_seen_at", 'removedAt', x."removed_at") order by x."external_id"), '[]'::jsonb)
  from "better_supabase"."connection_mappings" x
  where x."connection_id" = stale_connection_mappings.connection_id
    and x."resource" = coalesce(stale_connection_mappings.resource, '')
    and x."removed_at" is null
    and x."last_seen_at" < stale_connection_mappings.seen_before
$function$;

CREATE OR REPLACE FUNCTION better_supabase.upsert_connection (
  tenant     uuid,
  provider   text,
  account_id text,
  connection jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.upsert_connection_mappings (
  connection_id uuid,
  resource      text,
  items         jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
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
$function$;
