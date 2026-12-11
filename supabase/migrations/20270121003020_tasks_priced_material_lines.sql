-- task material lines gain price, cost, VAT rate, billable and invoice columns
-- (tasks@11). The checks are added NOT VALID here and validated in the next migration, so
-- the table is not locked against writes while existing rows are checked.
SET lock_timeout = '5s';

SET local check_function_bodies = off;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "description" text;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "unit_amount" bigint;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "unit_cost" bigint;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "tax_rate_bps" integer;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "billable" boolean NOT NULL DEFAULT true;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "invoiced_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD COLUMN "invoice_ref" text;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "description" text;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "unit_amount" bigint;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "unit_cost" bigint;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "tax_rate_bps" integer;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "billable" boolean NOT NULL DEFAULT true;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "invoiced_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD COLUMN "invoice_ref" text;

CREATE OR REPLACE FUNCTION api.maintenance_request_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."maintenance_request_material_totals"($1) $function$;

CREATE OR REPLACE FUNCTION api.mark_maintenance_request_materials_invoiced (
  task        uuid,
  line_ids    uuid[],
  invoice_ref text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."mark_maintenance_request_materials_invoiced"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.mark_work_item_materials_invoiced (
  task        uuid,
  line_ids    uuid[],
  invoice_ref text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."mark_work_item_materials_invoiced"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.work_item_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."work_item_material_totals"($1) $function$;

CREATE OR REPLACE FUNCTION better_supabase.list_maintenance_request_materials (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'taskId', y."maintenance_request_id", 'variantId', y."variant_id", 'description', y."description", 'quantity', y."quantity", 'unit', y."unit", 'unitAmount', y."unit_amount", 'unitCost', y."unit_cost", 'taxRateBps', y."tax_rate_bps", 'billable', y."billable", 'invoicedAt', y."invoiced_at", 'invoiceRef', y."invoice_ref", 'rank', y."rank") order by y."rank", y."id"), '[]'::jsonb)
  from "better_supabase"."maintenance_requests" x
  join "better_supabase"."maintenance_request_material_lines" y on y."maintenance_request_id" = x."id"
  where x."id" = list_maintenance_request_materials.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'facilities.read'), false))
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_work_item_materials (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'taskId', y."work_item_id", 'variantId', y."variant_id", 'description', y."description", 'quantity', y."quantity", 'unit', y."unit", 'unitAmount', y."unit_amount", 'unitCost', y."unit_cost", 'taxRateBps', y."tax_rate_bps", 'billable', y."billable", 'invoicedAt', y."invoiced_at", 'invoiceRef', y."invoice_ref", 'rank', y."rank") order by y."rank", y."id"), '[]'::jsonb)
  from "better_supabase"."work_items" x
  join "better_supabase"."work_item_material_lines" y on y."work_item_id" = x."id"
  where x."id" = list_work_item_materials.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'tasks.read'), false))
$function$;

CREATE OR REPLACE FUNCTION better_supabase.maintenance_request_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'lines', count(y."id"),
    'amount', coalesce(sum(round(y."quantity" * y."unit_amount")), 0)::bigint,
    'tax', coalesce(sum(round(round(y."quantity" * y."unit_amount") * coalesce(y."tax_rate_bps", 0) / 10000.0)), 0)::bigint,
    'cost', coalesce(sum(round(y."quantity" * y."unit_cost")), 0)::bigint,
    'unbilledAmount', coalesce(sum(round(y."quantity" * y."unit_amount")) filter (where y."billable" and y."invoiced_at" is null), 0)::bigint
  )
  from "better_supabase"."maintenance_requests" x
  left join "better_supabase"."maintenance_request_material_lines" y on y."maintenance_request_id" = x."id"
  where x."id" = maintenance_request_material_totals.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'facilities.read'), false))
  having count(x."id") > 0
$function$;

CREATE OR REPLACE FUNCTION better_supabase.mark_maintenance_request_materials_invoiced (
  task        uuid,
  line_ids    uuid[],
  invoice_ref text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."maintenance_requests";
  v_ids uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if mark_maintenance_request_materials_invoiced.line_ids is null or cardinality(mark_maintenance_request_materials_invoiced.line_ids) = 0 then
    raise exception 'pass at least one material line' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  select * into v_row from "better_supabase"."maintenance_requests" x
  where x."id" = mark_maintenance_request_materials_invoiced.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'facilities.write'), false) or better_supabase.record_shared((x."tenant_id")::text, 'maintenance_request', (x."id")::text, 'write')) and x."archived_at" is null;
  if v_row."id" is null then
    raise exception 'work item not found' using errcode = 'P0002', hint = 'TASK_NOT_FOUND';
  end if;
  with marked as (
    update "better_supabase"."maintenance_request_material_lines" y set "invoiced_at" = now(), "invoice_ref" = nullif(btrim(mark_maintenance_request_materials_invoiced.invoice_ref), '')
    where y."maintenance_request_id" = v_row."id"
      and y."id" = any (mark_maintenance_request_materials_invoiced.line_ids)
      and y."invoiced_at" is null
      and y."billable"
    returning y."id"
  )
  select coalesce(array_agg(marked."id" order by marked."id"), '{}') into v_ids from marked;
  if cardinality(v_ids) <> (select count(distinct u) from unnest(mark_maintenance_request_materials_invoiced.line_ids) u) then
    raise exception 'each line must be a billable, uninvoiced material line of this work item' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  return to_jsonb(v_ids);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.mark_work_item_materials_invoiced (
  task        uuid,
  line_ids    uuid[],
  invoice_ref text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."work_items";
  v_ids uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if mark_work_item_materials_invoiced.line_ids is null or cardinality(mark_work_item_materials_invoiced.line_ids) = 0 then
    raise exception 'pass at least one material line' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  select * into v_row from "better_supabase"."work_items" x
  where x."id" = mark_work_item_materials_invoiced.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'tasks.write'), false) or better_supabase.record_shared((x."tenant_id")::text, 'work_item', (x."id")::text, 'write')) and x."archived_at" is null;
  if v_row."id" is null then
    raise exception 'work item not found' using errcode = 'P0002', hint = 'TASK_NOT_FOUND';
  end if;
  with marked as (
    update "better_supabase"."work_item_material_lines" y set "invoiced_at" = now(), "invoice_ref" = nullif(btrim(mark_work_item_materials_invoiced.invoice_ref), '')
    where y."work_item_id" = v_row."id"
      and y."id" = any (mark_work_item_materials_invoiced.line_ids)
      and y."invoiced_at" is null
      and y."billable"
    returning y."id"
  )
  select coalesce(array_agg(marked."id" order by marked."id"), '{}') into v_ids from marked;
  if cardinality(v_ids) <> (select count(distinct u) from unnest(mark_work_item_materials_invoiced.line_ids) u) then
    raise exception 'each line must be a billable, uninvoiced material line of this work item' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  return to_jsonb(v_ids);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.upsert_maintenance_request_material_line (
  task    uuid,
  line_id uuid,
  attrs   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_requests";
  v_id uuid := upsert_maintenance_request_material_line.line_id;
  v_last text;
  v_line "better_supabase"."maintenance_request_material_lines";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if jsonb_typeof(upsert_maintenance_request_material_line.attrs) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  select * into v_row from "better_supabase"."maintenance_requests" x
  where x."id" = upsert_maintenance_request_material_line.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'facilities.write'), false) or better_supabase.record_shared((x."tenant_id")::text, 'maintenance_request', (x."id")::text, 'write')) and x."archived_at" is null;
  if v_row."id" is null then
    raise exception 'work item not found' using errcode = 'P0002', hint = 'TASK_NOT_FOUND';
  end if;
  if v_id is null then
    select max(y."rank") into v_last from "better_supabase"."maintenance_request_material_lines" y where y."maintenance_request_id" = v_row."id";
    insert into "better_supabase"."maintenance_request_material_lines" ("tenant_id", "maintenance_request_id", "variant_id", "quantity", "unit", "description", "unit_amount", "unit_cost", "tax_rate_bps", "billable", "rank")
    values (v_row."tenant_id", v_row."id", nullif(upsert_maintenance_request_material_line.attrs ->> 'variantId', '')::uuid, nullif(upsert_maintenance_request_material_line.attrs ->> 'quantity', '')::numeric, nullif(btrim(upsert_maintenance_request_material_line.attrs ->> 'unit'), ''), nullif(btrim(upsert_maintenance_request_material_line.attrs ->> 'description'), ''), nullif(upsert_maintenance_request_material_line.attrs ->> 'unitAmount', '')::bigint, nullif(upsert_maintenance_request_material_line.attrs ->> 'unitCost', '')::bigint, nullif(upsert_maintenance_request_material_line.attrs ->> 'taxRateBps', '')::integer, coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'billable', '')::boolean, true), coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'rank', ''), case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end))
    returning * into v_line;
  else
    if exists (select 1 from "better_supabase"."maintenance_request_material_lines" y where y."id" = v_id and y."maintenance_request_id" = v_row."id" and y."invoiced_at" is not null) then
      raise exception 'an invoiced material line can''t change' using errcode = '22023', hint = 'TASK_LINE_INVOICED';
    end if;
    update "better_supabase"."maintenance_request_material_lines" y set "variant_id" = coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'variantId', '')::uuid, "variant_id"), "quantity" = coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'quantity', '')::numeric, "quantity"), "unit" = case when upsert_maintenance_request_material_line.attrs ? 'unit' then nullif(btrim(upsert_maintenance_request_material_line.attrs ->> 'unit'), '') else "unit" end, "description" = case when upsert_maintenance_request_material_line.attrs ? 'description' then nullif(btrim(upsert_maintenance_request_material_line.attrs ->> 'description'), '') else "description" end, "unit_amount" = case when upsert_maintenance_request_material_line.attrs ? 'unitAmount' then nullif(upsert_maintenance_request_material_line.attrs ->> 'unitAmount', '')::bigint else "unit_amount" end, "unit_cost" = case when upsert_maintenance_request_material_line.attrs ? 'unitCost' then nullif(upsert_maintenance_request_material_line.attrs ->> 'unitCost', '')::bigint else "unit_cost" end, "tax_rate_bps" = case when upsert_maintenance_request_material_line.attrs ? 'taxRateBps' then nullif(upsert_maintenance_request_material_line.attrs ->> 'taxRateBps', '')::integer else "tax_rate_bps" end, "billable" = case when upsert_maintenance_request_material_line.attrs ? 'billable' then coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'billable', '')::boolean, true) else "billable" end, "rank" = coalesce(nullif(upsert_maintenance_request_material_line.attrs ->> 'rank', ''), "rank")
    where y."id" = v_id and y."maintenance_request_id" = v_row."id"
    returning * into v_line;
    if v_line."id" is null then
      raise exception 'no such line on this work item' using errcode = '22023', hint = 'TASK_LINE_INVALID';
    end if;
  end if;
  return jsonb_build_object('id', v_line."id", 'taskId', v_line."maintenance_request_id", 'rank', v_line."rank");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.upsert_work_item_material_line (
  task    uuid,
  line_id uuid,
  attrs   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."work_items";
  v_id uuid := upsert_work_item_material_line.line_id;
  v_last text;
  v_line "better_supabase"."work_item_material_lines";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if jsonb_typeof(upsert_work_item_material_line.attrs) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'TASK_LINE_INVALID';
  end if;
  select * into v_row from "better_supabase"."work_items" x
  where x."id" = upsert_work_item_material_line.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'tasks.write'), false) or better_supabase.record_shared((x."tenant_id")::text, 'work_item', (x."id")::text, 'write')) and x."archived_at" is null;
  if v_row."id" is null then
    raise exception 'work item not found' using errcode = 'P0002', hint = 'TASK_NOT_FOUND';
  end if;
  if v_id is null then
    select max(y."rank") into v_last from "better_supabase"."work_item_material_lines" y where y."work_item_id" = v_row."id";
    insert into "better_supabase"."work_item_material_lines" ("tenant_id", "work_item_id", "variant_id", "quantity", "unit", "description", "unit_amount", "unit_cost", "tax_rate_bps", "billable", "rank")
    values (v_row."tenant_id", v_row."id", nullif(upsert_work_item_material_line.attrs ->> 'variantId', '')::uuid, nullif(upsert_work_item_material_line.attrs ->> 'quantity', '')::numeric, nullif(btrim(upsert_work_item_material_line.attrs ->> 'unit'), ''), nullif(btrim(upsert_work_item_material_line.attrs ->> 'description'), ''), nullif(upsert_work_item_material_line.attrs ->> 'unitAmount', '')::bigint, nullif(upsert_work_item_material_line.attrs ->> 'unitCost', '')::bigint, nullif(upsert_work_item_material_line.attrs ->> 'taxRateBps', '')::integer, coalesce(nullif(upsert_work_item_material_line.attrs ->> 'billable', '')::boolean, true), coalesce(nullif(upsert_work_item_material_line.attrs ->> 'rank', ''), case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end))
    returning * into v_line;
  else
    if exists (select 1 from "better_supabase"."work_item_material_lines" y where y."id" = v_id and y."work_item_id" = v_row."id" and y."invoiced_at" is not null) then
      raise exception 'an invoiced material line can''t change' using errcode = '22023', hint = 'TASK_LINE_INVOICED';
    end if;
    update "better_supabase"."work_item_material_lines" y set "variant_id" = coalesce(nullif(upsert_work_item_material_line.attrs ->> 'variantId', '')::uuid, "variant_id"), "quantity" = coalesce(nullif(upsert_work_item_material_line.attrs ->> 'quantity', '')::numeric, "quantity"), "unit" = case when upsert_work_item_material_line.attrs ? 'unit' then nullif(btrim(upsert_work_item_material_line.attrs ->> 'unit'), '') else "unit" end, "description" = case when upsert_work_item_material_line.attrs ? 'description' then nullif(btrim(upsert_work_item_material_line.attrs ->> 'description'), '') else "description" end, "unit_amount" = case when upsert_work_item_material_line.attrs ? 'unitAmount' then nullif(upsert_work_item_material_line.attrs ->> 'unitAmount', '')::bigint else "unit_amount" end, "unit_cost" = case when upsert_work_item_material_line.attrs ? 'unitCost' then nullif(upsert_work_item_material_line.attrs ->> 'unitCost', '')::bigint else "unit_cost" end, "tax_rate_bps" = case when upsert_work_item_material_line.attrs ? 'taxRateBps' then nullif(upsert_work_item_material_line.attrs ->> 'taxRateBps', '')::integer else "tax_rate_bps" end, "billable" = case when upsert_work_item_material_line.attrs ? 'billable' then coalesce(nullif(upsert_work_item_material_line.attrs ->> 'billable', '')::boolean, true) else "billable" end, "rank" = coalesce(nullif(upsert_work_item_material_line.attrs ->> 'rank', ''), "rank")
    where y."id" = v_id and y."work_item_id" = v_row."id"
    returning * into v_line;
    if v_line."id" is null then
      raise exception 'no such line on this work item' using errcode = '22023', hint = 'TASK_LINE_INVALID';
    end if;
  end if;
  return jsonb_build_object('id', v_line."id", 'taskId', v_line."work_item_id", 'rank', v_line."rank");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.work_item_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'lines', count(y."id"),
    'amount', coalesce(sum(round(y."quantity" * y."unit_amount")), 0)::bigint,
    'tax', coalesce(sum(round(round(y."quantity" * y."unit_amount") * coalesce(y."tax_rate_bps", 0) / 10000.0)), 0)::bigint,
    'cost', coalesce(sum(round(y."quantity" * y."unit_cost")), 0)::bigint,
    'unbilledAmount', coalesce(sum(round(y."quantity" * y."unit_amount")) filter (where y."billable" and y."invoiced_at" is null), 0)::bigint
  )
  from "better_supabase"."work_items" x
  left join "better_supabase"."work_item_material_lines" y on y."work_item_id" = x."id"
  where x."id" = work_item_material_totals.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'tasks.read'), false))
  having count(x."id") > 0
$function$;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD CONSTRAINT "bsb_maintenance_request_material_lines_description_check" CHECK (((char_length(description) >= 1) AND (char_length(description) <= 500))) NOT VALID;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD CONSTRAINT "bsb_maintenance_request_material_lines_invoice_ref_check" CHECK (((char_length(invoice_ref) >= 1) AND (char_length(invoice_ref) <= 200))) NOT VALID;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD CONSTRAINT "bsb_maintenance_request_material_lines_tax_rate_bps_check" CHECK (((tax_rate_bps >= 0) AND (tax_rate_bps <= 10000))) NOT VALID;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD CONSTRAINT "bsb_maintenance_request_material_lines_unit_amount_check" CHECK ((unit_amount >= 0)) NOT VALID;

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  ADD CONSTRAINT "bsb_maintenance_request_material_lines_unit_cost_check" CHECK ((unit_cost >= 0)) NOT VALID;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD CONSTRAINT "bsb_work_item_material_lines_description_check" CHECK (((char_length(description) >= 1) AND (char_length(description) <= 500))) NOT VALID;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD CONSTRAINT "bsb_work_item_material_lines_invoice_ref_check" CHECK (((char_length(invoice_ref) >= 1) AND (char_length(invoice_ref) <= 200))) NOT VALID;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD CONSTRAINT "bsb_work_item_material_lines_tax_rate_bps_check" CHECK (((tax_rate_bps >= 0) AND (tax_rate_bps <= 10000))) NOT VALID;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD CONSTRAINT "bsb_work_item_material_lines_unit_amount_check" CHECK ((unit_amount >= 0)) NOT VALID;

ALTER TABLE "better_supabase"."work_item_material_lines"
  ADD CONSTRAINT "bsb_work_item_material_lines_unit_cost_check" CHECK ((unit_cost >= 0)) NOT VALID;

REVOKE ALL ON FUNCTION "api"."maintenance_request_material_totals"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."maintenance_request_material_totals"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."mark_maintenance_request_materials_invoiced"(uuid, uuid[], text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."mark_maintenance_request_materials_invoiced"(uuid, uuid[], text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."mark_work_item_materials_invoiced"(uuid, uuid[], text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."mark_work_item_materials_invoiced"(uuid, uuid[], text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."work_item_material_totals"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."work_item_material_totals"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."maintenance_request_material_totals"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."maintenance_request_material_totals"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."mark_maintenance_request_materials_invoiced"(uuid, uuid[], text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."mark_maintenance_request_materials_invoiced"(uuid, uuid[], text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."mark_work_item_materials_invoiced"(uuid, uuid[], text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."mark_work_item_materials_invoiced"(uuid, uuid[], text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."work_item_material_totals"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."work_item_material_totals"(uuid) TO "authenticated", "service_role";
