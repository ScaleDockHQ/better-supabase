SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.invoice_task_materials (
  invoice  uuid,
  task     uuid,
  line_ids uuid[] DEFAULT NULL::uuid[]
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."invoice_task_materials"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_task_materials (
  invoice  uuid,
  task     uuid,
  line_ids uuid[] DEFAULT NULL::uuid[]
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."invoices";
  v_material record;
  v_position integer;
  v_line uuid;
  v_pairs jsonb := '[]'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = invoice_task_materials.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not edit this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = invoice_task_materials.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft changes' using errcode = '55000', hint = 'INVOICE_NOT_DRAFT';
  end if;
  if v_row."kind" <> 'invoice' or v_row."direction" <> 'sales' then
    raise exception 'materials are billed on a sales invoice' using errcode = '22023', hint = 'INVOICE_MATERIALS_INVALID';
  end if;
  if not exists (select 1 from "better_supabase"."work_items" x
    where x."id" = invoice_task_materials.task and x."tenant_id" = v_row."tenant_id" and x."archived_at" is null) then
    raise exception 'no such work item in this invoice''s organization' using errcode = '22023', hint = 'INVOICE_MATERIALS_INVALID';
  end if;
  if invoice_task_materials.line_ids is not null and (cardinality(invoice_task_materials.line_ids) = 0
    or exists (select 1 from unnest(invoice_task_materials.line_ids) u(id) where not exists (
      select 1 from "better_supabase"."work_item_material_lines" y
      where y."id" = u.id and y."work_item_id" = invoice_task_materials.task and y."invoiced_at" is null and y."billable"
        and y."unit_amount" is not null and y."quantity" > 0))) then
    raise exception 'each line must be a billable, uninvoiced, priced material line of this work item' using errcode = '22023', hint = 'INVOICE_MATERIALS_INVALID';
  end if;
  select coalesce(max(z."position"), 0) into v_position from "better_supabase"."invoice_lines" z where z."parent_id" = v_row."id";
  for v_material in
    select y.* from "better_supabase"."work_item_material_lines" y
    where y."work_item_id" = invoice_task_materials.task and y."invoiced_at" is null and y."billable"
      and y."unit_amount" is not null and y."quantity" > 0
      and (invoice_task_materials.line_ids is null or y."id" = any (invoice_task_materials.line_ids))
    order by y."rank", y."id"
    for update of y
  loop
    v_position := v_position + 1;
    insert into "better_supabase"."invoice_lines" ("tenant_id", "parent_id", "description", "quantity", "unit_amount", "tax_rate_bps", "unit_cost", "unit", "position")
    values (v_row."tenant_id", v_row."id", coalesce(nullif(btrim(v_material."description"), ''), 'Material'), v_material."quantity", v_material."unit_amount", coalesce(v_material."tax_rate_bps", 0), v_material."unit_cost", v_material."unit", v_position)
    returning "id" into v_line;
    perform "better_supabase"."mark_work_item_materials_invoiced"(invoice_task_materials.task, array[v_material."id"], v_line::text);
    v_pairs := v_pairs || jsonb_build_array(jsonb_build_object('materialLineId', v_material."id", 'invoiceLineId', v_line));
  end loop;
  if jsonb_array_length(v_pairs) = 0 then
    raise exception 'the work item has no billable, uninvoiced, priced material lines' using errcode = '22023', hint = 'INVOICE_MATERIALS_INVALID';
  end if;
  update "better_supabase"."invoices" x set "updated_at" = now() where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event('invoice.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  return jsonb_build_object('invoice', (select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) from "better_supabase"."invoices" x where x."id" = v_row."id"), 'lines', v_pairs);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."invoice_task_materials"(uuid, uuid, uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."invoice_task_materials"(uuid, uuid, uuid[]) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."invoice_task_materials"(uuid, uuid, uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."invoice_task_materials"(uuid, uuid, uuid[]) TO "authenticated", "service_role";
