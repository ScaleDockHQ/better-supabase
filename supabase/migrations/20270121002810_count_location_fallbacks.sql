SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.import_stock_count (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid := (import_stock_count.item ->> 'tenant')::uuid;
  v_data jsonb := import_stock_count.item -> 'data';
  v_location uuid;
  v_id uuid;
  v_status text;
  v_updated timestamptz;
  v_entry jsonb;
  v_variant uuid;
  v_bin uuid;
  v_lot uuid;
  v_serial text;
  v_counted numeric;
  v_expected numeric;
  v_defaulted boolean := false;
  v_named text;
  v_warnings jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(v_data -> 'lines') is distinct from 'array' then
    raise exception 'a stock count needs a list of lines' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_location := nullif(v_data ->> 'locationId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'locationId is a uuid' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_location is null and nullif(v_data ->> 'location', '') is null then
    -- Without a location the count goes to the organization's only active one.
    select min(x."id"::text)::uuid into v_location from "better_supabase"."inventory_locations" x
    where x."tenant_id" = v_tenant and x."active"
    having count(*) = 1;
    if v_location is null and not exists (select 1 from "better_supabase"."inventory_locations" x where x."tenant_id" = v_tenant and x."active") then
      insert into "better_supabase"."inventory_locations" as x ("tenant_id", "code", "name")
      values (v_tenant, 'MAIN', 'Main warehouse')
      on conflict ("tenant_id", "code") do update set "active" = true, "updated_at" = now()
      returning x."id" into v_location;
    end if;
  elsif v_location is null then
    select x."id" into v_location from "better_supabase"."inventory_locations" x where x."tenant_id" = v_tenant and x."code" = v_data ->> 'location';
  elsif not exists (select 1 from "better_supabase"."inventory_locations" x where x."id" = v_location and x."tenant_id" = v_tenant) then
    v_location := null;
  end if;
  if v_location is null then
    raise exception 'the count''s location isn''t in this organization, or the count names none and the organization has more than one active location' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if import_stock_count.subject_id is null then
    insert into "better_supabase"."stock_counts" as x ("tenant_id", "location_id", "note")
    values (v_tenant, v_location, nullif(btrim(v_data ->> 'note'), ''))
    returning x."id", x."updated_at" into v_id, v_updated;
  else
    select x."id", x."status" into v_id, v_status from "better_supabase"."stock_counts" x
    where x."id" = import_stock_count.subject_id::uuid and x."tenant_id" = v_tenant for update;
    if v_id is null then
      raise exception 'the stock count no longer exists' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    if v_status <> 'open' then
      raise exception 'a posted or cancelled count can''t be imported again' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    update "better_supabase"."stock_counts" x set "location_id" = v_location, "note" = nullif(btrim(v_data ->> 'note'), ''), "updated_at" = now()
    where x."id" = v_id returning x."updated_at" into v_updated;
    delete from "better_supabase"."stock_count_lines" y where y."count_id" = v_id and y."movement_id" is null;
  end if;
  for v_entry in select e from jsonb_array_elements(v_data -> 'lines') e loop
    begin
      v_variant := nullif(v_entry ->> 'variantId', '')::uuid;
      v_bin := nullif(v_entry ->> 'binId', '')::uuid;
      v_lot := nullif(v_entry ->> 'lotId', '')::uuid;
      v_counted := (v_entry ->> 'counted')::numeric;
      v_expected := (v_entry ->> 'expected')::numeric;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'ids are uuids and counted and expected are numbers' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
    if v_variant is null then
      select y."id" into v_variant from "better_supabase"."product_variants" y where y."tenant_id" = v_tenant and y."sku" = v_entry ->> 'sku';
    end if;
    if v_variant is null or not exists (select 1 from "better_supabase"."product_variants" y where y."id" = v_variant and y."tenant_id" = v_tenant) then
      raise exception 'a line''s variant isn''t in this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    if v_bin is null and nullif(v_entry ->> 'bin', '') is not null then
      select y."id" into v_bin from "better_supabase"."stock_bins" y where y."tenant_id" = v_tenant and y."location_id" = v_location and y."code" = v_entry ->> 'bin';
      if v_bin is null then
        raise exception 'a line''s bin isn''t at the location' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
      end if;
    end if;
    if v_lot is null and nullif(v_entry ->> 'lot', '') is not null then
      select y."id" into v_lot from "better_supabase"."stock_lots" y where y."tenant_id" = v_tenant and y."variant_id" = v_variant and y."code" = v_entry ->> 'lot';
      if v_lot is null then
        raise exception 'a line''s lot isn''t a lot of its variant' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
      end if;
    end if;
    v_serial := nullif(btrim(v_entry ->> 'serial'), '');
    if v_counted is null or v_counted < 0 or (v_serial is not null and (v_counted not in (0, 1) or v_bin is not null or v_lot is not null)) then
      raise exception 'a line needs a counted quantity of zero or more, and a serial is counted 0 or 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    insert into "better_supabase"."stock_count_lines" as x ("tenant_id", "count_id", "variant_id", "bin_id", "lot_id", "serial", "expected", "counted")
    values (v_tenant, v_id, v_variant, v_bin, v_lot, v_serial,
      coalesce(v_expected, "better_supabase"."count_expected"(v_variant, v_location, v_bin, v_lot, v_serial)), v_counted)
    on conflict ("count_id", "variant_id", coalesce("bin_id", '00000000-0000-4000-8000-000000000000'::uuid), coalesce("lot_id", '00000000-0000-4000-8000-000000000000'::uuid), coalesce("serial", '')) do update
      set "counted" = excluded."counted", "expected" = excluded."expected", "updated_at" = now();
  end loop;
  return jsonb_build_object('subjectId', v_id::text, 'updatedAt', v_updated, 'warnings', v_warnings);
end;
$function$;
