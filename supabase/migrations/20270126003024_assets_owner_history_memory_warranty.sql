-- squawk-ignore-file ban-drop-not-null
-- Warranty version 2 lets a claim name no asset. Readers already take a null
-- asset_id (the TypeScript client types it string | null), and writers that
-- pass one keep working, so no client breaks.
SET local check_function_bodies = off;

DROP POLICY "bsb_memories_read" ON "better_supabase"."memories";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."memories";

DROP INDEX "better_supabase"."bsb_warranty_claims_asset_idx";

ALTER TABLE "better_supabase"."warranty_claims"
  ALTER COLUMN "asset_id" DROP NOT NULL;

CREATE OR REPLACE FUNCTION better_supabase.asset_ownership_history (
  asset_id  uuid,
  page_size integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."assets"%rowtype;
begin
  select * into v_row from "better_supabase"."assets" x where x."id" = asset_ownership_history.asset_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', z.id, 'assetId', z.asset, 'ownerType', z.owner_type, 'ownerId', z.owner_id, 'ownership', z.ownership, 'ownerName', z.owner_name, 'note', z.note, 'changedBy', z.changed_by, 'startedAt', z.started_at, 'endedAt', z.ended_at) order by z.started_at desc, z.id)
    from (
      select p.* from (select y."id" as id, y."asset_id" as asset, y."assignee_type" as owner_type, y."assignee_id" as owner_id, y."ownership"::text as ownership, null::text as owner_name, y."note" as note, y."assigned_by" as changed_by, y."assigned_at" as started_at, y."released_at" as ended_at from "better_supabase"."asset_assignments" y where y."ownership" is not null) p where p.asset = v_row."id"
      order by p.started_at desc, p.id
      limit least(greatest(coalesce(asset_ownership_history.page_size, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.assets_owned_by (
  owner_id   text,
  owner_type text                     DEFAULT NULL::text,
  at         timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  page_size  integer                  DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_at timestamptz := coalesce(assets_owned_by.at, now());
begin
  if assets_owned_by.owner_id is null or assets_owned_by.owner_type is null then
    raise exception 'an owner needs a type and an id' using errcode = '22023', hint = 'ASSETS_OWNER_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.started_at desc, z.id)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'locationId', x."location_id", 'parentId', x."parent_id", 'kind', x."kind", 'name', x."name", 'tag', x."tag", 'serialNumber', x."serial_number", 'ownership', x."ownership", 'status', x."status", 'assigneeType', x."assignee_type", 'assigneeId', x."assignee_id", 'latitude', x."latitude", 'longitude', x."longitude", 'metadata', x."metadata", 'retiredAt', x."retired_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('acquisitionCost', x."acquisition_cost"::text, 'currency', x."currency", 'acquiredOn', x."acquired_on", 'usefulLifeMonths', x."useful_life_months", 'residualValue', x."residual_value"::text, 'depreciationMethod', x."depreciation_method", 'depreciationRateBps', x."depreciation_rate_bps", 'disposedOn', x."disposed_on", 'disposalAmount', x."disposal_amount"::text) || jsonb_build_object('period', jsonb_build_object('id', p.id, 'assetId', p.asset, 'ownerType', p.owner_type, 'ownerId', p.owner_id, 'ownership', p.ownership, 'ownerName', p.owner_name, 'note', p.note, 'changedBy', p.changed_by, 'startedAt', p.started_at, 'endedAt', p.ended_at)) as item, p.started_at, x."id" as id
      from (select y."id" as id, y."asset_id" as asset, y."assignee_type" as owner_type, y."assignee_id" as owner_id, y."ownership"::text as ownership, null::text as owner_name, y."note" as note, y."assigned_by" as changed_by, y."assigned_at" as started_at, y."released_at" as ended_at from "better_supabase"."asset_assignments" y where y."ownership" is not null) p
      join "better_supabase"."assets" x on x."id" = p.asset
      where p.id in (
        select y."id" from "better_supabase"."asset_assignments" y
        where y."assignee_type" = assets_owned_by.owner_type and y."assignee_id" = assets_owned_by.owner_id
          and y."assigned_at" <= v_at
          and (y."released_at" is null or y."released_at" > v_at)
      )
        and ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'assets.read'), false)) or (x."assignee_type" = 'member' and coalesce(x."assignee_id" = auth.uid()::text, false)))
      order by p.started_at desc, x."id"
      limit least(greatest(coalesce(assets_owned_by.page_size, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_warranty_claim (
  tenant uuid,
  input  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), '')
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase".emit_event('warranty_claim.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status"), 'warranty-claims/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/warranty');
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$function$;

CREATE INDEX bsb_warranty_claims_asset_idx ON better_supabase.warranty_claims USING btree (tenant_id, asset_id)
  WHERE (asset_id IS NOT NULL);

CREATE POLICY "bsb_memories_read" ON "better_supabase"."memories"
  FOR SELECT
  TO "authenticated"
  USING
    (((((owner_id = ( SELECT auth.uid() AS uid)) AND (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('memory.read'::text) AS tenant_ids_with)))) OR ((owner_id IS
    NULL) AND (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('memory.read'::text) AS tenant_ids_with))))) AND (archived_at IS NULL)));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."memories"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR ((((owner_id = ( SELECT auth.uid() AS uid)) AND (tenant_id = ANY
    (ARRAY( SELECT better_supabase.tenant_ids_with('memory.read'::text) AS tenant_ids_with)))) OR
    ((owner_id IS NULL) AND (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('memory.read'::text) AS tenant_ids_with))))) AND (archived_at IS NULL))));
