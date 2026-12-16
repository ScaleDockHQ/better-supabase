SET local check_function_bodies = off;

DROP POLICY "bsb_document_links_read" ON "better_supabase"."document_links";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."document_links";

-- The function takes the target type; the new signature follows with a default, so
-- calls by name keep working.
-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."get_document_lines"(uuid, text, text);

-- The function takes a link kind; the new signature follows with a default, so
-- calls by name keep working.
-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."link_documents"(uuid, text, text, text, text, jsonb);

CREATE OR REPLACE FUNCTION api.contract_from_quote (
  quote uuid,
  attrs jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."contract_from_quote"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.get_document_lines (
  tenant      uuid,
  doc_type    text,
  doc_id      text,
  target_type text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."get_document_lines"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.invoice_from_contract (
  contract uuid,
  attrs    jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."invoice_from_contract"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.invoice_from_order (
  order_id uuid,
  attrs    jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."invoice_from_order"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.invoice_from_purchase_order (
  purchase_order uuid,
  attrs          jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."invoice_from_purchase_order"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.invoice_from_work_order (
  work_order_id uuid,
  attrs         jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."invoice_from_work_order"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.link_documents (
  tenant      uuid,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  lines       jsonb DEFAULT NULL::jsonb,
  kind        text  DEFAULT 'copy'::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."link_documents"($1, $2, $3, $4, $5, $6, $7) $function$;

CREATE OR REPLACE FUNCTION api.time_from_work_order (
  work_order_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."time_from_work_order"($1) $function$;

CREATE OR REPLACE FUNCTION api.trace_document (
  tenant    uuid,
  doc_type  text,
  doc_id    text,
  direction text    DEFAULT 'sources'::text,
  max_depth integer DEFAULT 20
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."trace_document"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION better_supabase.assert_document_cancellable (
  tenant   uuid,
  doc_type text,
  doc_id   text
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.award_rfq (
  rfq_id   uuid,
  quote_id uuid,
  location uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    if exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id" and y."variant_id" is null) then
      raise exception 'every line needs a variantId to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    v_order := ("better_supabase"."upsert_purchase_order"(
      v_row."tenant_id", null, award_rfq.location, v_invitation."supplier_type", v_invitation."supplier_id",
      v_row."currency",
      case when v_quote."lead_time_days" is null then null else now() + make_interval(days => v_quote."lead_time_days") end,
      (select jsonb_agg(jsonb_build_object('variantId', y."variant_id", 'quantity', y."quantity", 'unitCost', z."unit_amount"::text) order by y."ordinal")
        from "better_supabase"."rfq_lines" y join "better_supabase"."rfq_quote_lines" z on z."line_id" = y."id" and z."quote_id" = v_quote."id"
        where y."rfq_id" = v_row."id"),
      v_row."number"
    ) ->> 'id')::uuid;
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  if v_order is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'rfq', v_row."id"::text, 'purchase_order', v_order::text, null, 'lineage', null);
  end if;
  perform "better_supabase".emit_event('rfq.awarded', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"), 'rfqs/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rfqs');
  perform better_supabase.audit_event(
    event_type => 'rfq.awarded',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation awarded',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.cancel_purchase_order (
  purchase_order uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency, x."exchange_rate" as exchange_rate,
    coalesce(x."origin_type" = 'order', false) and x."origin_id" is not null as drop_ship
  into v_row from "better_supabase"."purchase_orders" x where x."id" = cancel_purchase_order.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.read'), false)) then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status not in ('draft', 'ordered', 'partially_received') then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if v_row.status <> 'draft' then
    update "better_supabase"."stock_levels" x set "incoming" = greatest(x."incoming" - y.owed, 0), "updated_at" = now()
    from (select z."variant_id" as variant, sum(z."quantity_ordered" - z."quantity_canceled" - z."quantity_received") as owed
      from "better_supabase"."purchase_order_lines" z where z."purchase_order_id" = cancel_purchase_order.purchase_order group by z."variant_id") y
    where x."variant_id" = y.variant and x."location_id" = v_row.location;
  end if;
  update "better_supabase"."purchase_orders" x set "status" = 'cancelled', "updated_at" = now()
  where x."id" = cancel_purchase_order.purchase_order;
  perform "better_supabase".emit_event('purchase_order.cancelled', jsonb_build_object('organizationId', v_row.tenant, 'id', cancel_purchase_order.purchase_order, 'locationId', v_row.location, 'status', 'cancelled', 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || cancel_purchase_order.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.cancel_purchase_order_quantity (
  purchase_order uuid,
  lines          jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
  v_line record;
  v_backordered numeric;
  v_received numeric;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency, x."exchange_rate" as exchange_rate,
    coalesce(x."origin_type" = 'order', false) and x."origin_id" is not null as drop_ship
  into v_row from "better_supabase"."purchase_orders" x where x."id" = cancel_purchase_order_quantity.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.read'), false)) then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status not in ('ordered', 'partially_received') then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if jsonb_typeof(cancel_purchase_order_quantity.lines) is distinct from 'array' or jsonb_array_length(cancel_purchase_order_quantity.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(cancel_purchase_order_quantity.lines) e
      where jsonb_typeof(e) <> 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        or case when coalesce(e ->> 'quantity', '') ~ '^[0-9]{1,14}([.][0-9]{1,6})?$' then (e ->> 'quantity')::numeric <= 0 else true end
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(cancel_purchase_order_quantity.lines) e) <> jsonb_array_length(cancel_purchase_order_quantity.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a positive quantity each' using errcode = '22023', hint = 'INVENTORY_LINES_INVALID';
  end if;
  for v_line in
    select y."id" as id, y."variant_id" as variant,
      y."quantity_ordered" - y."quantity_canceled" - y."quantity_received" as owed, (e ->> 'quantity')::numeric as quantity
    from jsonb_array_elements(cancel_purchase_order_quantity.lines) e
    left join "better_supabase"."purchase_order_lines" y on y."id" = (e ->> 'lineId')::uuid and y."purchase_order_id" = cancel_purchase_order_quantity.purchase_order
  loop
    if v_line.id is null then
      raise exception 'a line isn''t on this purchase order' using errcode = 'P0002', hint = 'INVENTORY_LINE_NOT_FOUND';
    end if;
    if v_line.quantity > v_line.owed then
      raise exception 'a line would cancel more than it still owes' using errcode = '22023', hint = 'INVENTORY_OVER_CANCEL';
    end if;
    update "better_supabase"."purchase_order_lines" y set "quantity_canceled" = y."quantity_canceled" + v_line.quantity where y."id" = v_line.id;
    update "better_supabase"."stock_levels" x set "incoming" = greatest(x."incoming" - v_line.quantity, 0), "updated_at" = now()
    where x."variant_id" = v_line.variant and x."location_id" = v_row.location;
  end loop;
  select coalesce(sum(y."quantity_ordered" - y."quantity_canceled" - y."quantity_received"), 0), coalesce(sum(y."quantity_received"), 0)
  into v_backordered, v_received from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = cancel_purchase_order_quantity.purchase_order;
  v_status := case when v_backordered > 0 then v_row.status when v_received > 0 then 'received' else 'cancelled' end;
  update "better_supabase"."purchase_orders" x set "status" = v_status, "updated_at" = now()
  where x."id" = cancel_purchase_order_quantity.purchase_order;
  perform "better_supabase".emit_event('purchase_order.line_cancelled', jsonb_build_object('organizationId', v_row.tenant, 'id', cancel_purchase_order_quantity.purchase_order, 'locationId', v_row.location, 'status', v_status, 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || cancel_purchase_order_quantity.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return jsonb_build_object('status', v_status, 'backordered', v_backordered);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.claim_time_for_invoice (
  tenant    uuid,
  invoice   uuid,
  entry_ids jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
  v_entry text;
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (select coalesce(bool_and(h."status" = 'approved'), not coalesce((jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'requireApproval')::boolean, false))
        from "better_supabase"."hours_approval_entries" k join "better_supabase"."hours_approvals" h on h."id" = k."approval_id" where k."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  for v_entry in select jsonb_array_elements_text(claim_time_for_invoice.entry_ids) loop
    perform "better_supabase"."record_document_flow"(claim_time_for_invoice.tenant, 'time_entry', v_entry, 'invoice', claim_time_for_invoice.invoice::text, null, 'lineage', null);
  end loop;
  return v_claimed;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.contract_from_quote (
  quote uuid,
  attrs jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quote "better_supabase"."quotes";
  v_contract jsonb;
  v_id text;
begin
  select * into v_quote from "better_supabase"."quotes" x where x."id" = contract_from_quote.quote for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'quotes.read'), false)) or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'contracts.write'), false)) then
    raise exception 'no such quote you can make a contract from' using errcode = 'P0002', hint = 'CONTRACT_ORIGIN_NOT_FOUND';
  end if;
  if v_quote."status" <> 'accepted' then
    raise exception 'only an accepted quote becomes a contract' using errcode = '55000', hint = 'CONTRACT_QUOTE_NOT_ACCEPTED';
  end if;
  select y."target_id" into v_id
  from "better_supabase"."document_links" y
  join "better_supabase"."contracts" x on x."id" = better_supabase.try_column_type(y."target_id", (null::"better_supabase"."contracts")."id")
  where y."tenant_id" = v_quote."tenant_id" and y."source_type" = 'quote' and y."source_id" = v_quote."id"::text
    and y."target_type" = 'contract' and y."released_at" is null and x."status" <> 'terminated'
  limit 1;
  if v_id is not null then
    return "better_supabase"."get_contract"(v_id::uuid);
  end if;
  v_contract := "better_supabase"."create_contract"(v_quote."tenant_id", jsonb_strip_nulls(jsonb_build_object('title', v_quote."title", 'counterpartyType', coalesce(v_quote."company_type", v_quote."contact_type"), 'counterpartyId', coalesce(v_quote."company_id"::text, v_quote."contact_id"::text), 'value', v_quote."total"::text, 'currency', v_quote."currency")) || coalesce(contract_from_quote.attrs, '{}'::jsonb));
  perform "better_supabase"."record_document_flow"(v_quote."tenant_id", 'quote', v_quote."id"::text, 'contract', v_contract ->> 'id', null, 'copy', v_quote."total");
  return v_contract;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.copy_document (
  tenant      uuid,
  source_type text,
  source_id   text,
  target_type text,
  lines       jsonb DEFAULT NULL::jsonb,
  params      jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_case_action (
  case_id     uuid,
  type        text,
  title       text,
  assignee_id uuid                     DEFAULT NULL::uuid,
  due_at      timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  required    boolean                  DEFAULT true
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."cases";
  v_action "better_supabase"."case_actions";
  v_task uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."cases" x where x."id" = create_case_action.case_id for update;
  if not found then
    raise exception 'no such case' using errcode = 'P0002', hint = 'CASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'cases.read'), false)) then
    raise exception 'no such case' using errcode = 'P0002', hint = 'CASE_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'cases.write'), false))) or (coalesce(v_row."owner_id" = (select auth.uid()), false) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'cases.read'), false))))) then
    raise exception 'not allowed to change this case' using errcode = '42501', hint = 'CASE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the case is closed or canceled' using errcode = '55000', hint = 'CASE_CLOSED';
  end if;
  if coalesce(create_case_action.type, '') <> all (array['containment', 'correction', 'corrective', 'preventive', 'improvement']::text[]) then
    raise exception 'type is containment, correction, corrective, preventive or improvement' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  if coalesce(length(trim(create_case_action.title)), 0) = 0 then
    raise exception 'an action needs a title' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  v_task := ("better_supabase"."create_work_item"(v_row."tenant_id",
    jsonb_strip_nulls(jsonb_build_object('title', trim(create_case_action.title), 'dueAt', create_case_action.due_at)),
    case when create_case_action.assignee_id is null then '{}'::uuid[] else array[create_case_action.assignee_id] end
  ) ->> 'id')::uuid;
  insert into "better_supabase"."case_actions" ("tenant_id", "case_id", "task_id", "type", "required")
  values (v_row."tenant_id", v_row."id", v_task, create_case_action.type, coalesce(create_case_action.required, true))
  returning * into v_action;
  perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'case', v_row."id"::text, 'work_item', v_task::text, null, 'lineage', null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'work_item', v_task::text, 'case', v_row."id"::text, auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'work_item' and x."source_id" = v_task::text
    );
  perform "better_supabase".emit_event('case_action.created', jsonb_build_object('organizationId', v_row."tenant_id", 'caseId', v_row."id", 'kind', (select y."key" from "better_supabase"."case_kinds" y where y."id" = v_row."kind_id"), 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'actionId', v_action."id", 'taskId', v_task, 'type', v_action."type", 'required', v_action."required"), 'cases/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/cases');
  perform better_supabase.audit_event(
    event_type => 'case_action.created',
    category => 'data',
    target_type => 'case',
    record_id => v_row."id"::text,
    target_label => v_row."number" || ' ' || v_row."title",
    summary => 'case action added',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'caseId', v_row."id", 'kind', (select y."key" from "better_supabase"."case_kinds" y where y."id" = v_row."kind_id"), 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'actionId', v_action."id", 'taskId', v_task, 'type', v_action."type", 'required', v_action."required")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'kindId', v_row."kind_id", 'number', v_row."number", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'source', v_row."source", 'reporterId', v_row."reporter_id", 'reporterContact', v_row."reporter_contact", 'ownerId', v_row."owner_id", 'occurredAt', v_row."occurred_at", 'detectedAt', v_row."detected_at", 'dueOn', v_row."due_on", 'pipelineId', v_row."pipeline_id", 'stageId', v_row."stage_id", 'stageEnteredAt', v_row."stage_entered_at", 'status', v_row."status", 'rootCause', v_row."root_cause", 'rootCauseSubmissionId', v_row."root_cause_submission_id", 'effective', v_row."effective", 'effectivenessDueOn', v_row."effectiveness_due_on", 'effectivenessNote', v_row."effectiveness_note", 'effectivenessSubmissionId', v_row."effectiveness_submission_id", 'closedAt', v_row."closed_at", 'closedBy', v_row."closed_by", 'closeNote', v_row."close_note", 'rank', v_row."rank", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('actionId', v_action."id", 'taskId', v_task);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_employee (
  tenant uuid,
  attrs  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."employees";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', create_employee.tenant, 'employees.write'), false)) then
    raise exception 'not allowed to change employees' using errcode = '42501', hint = 'EMPLOYEE_FORBIDDEN';
  end if;
  if create_employee.attrs -> 'origin' ->> 'id' is not null then
    select * into v_row from "better_supabase"."employees" x
    where x."tenant_id" = create_employee.tenant
      and x."origin_type" = create_employee.attrs -> 'origin' ->> 'type'
      and x."origin_id" = create_employee.attrs -> 'origin' ->> 'id';
    if v_row."id" is not null then
      return to_jsonb(v_row);
    end if;
  end if;
  if nullif(trim(create_employee.attrs ->> 'name'), '') is null then
    raise exception 'an employee needs a name' using errcode = '23502', hint = 'EMPLOYEE_ATTRS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_employee_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_employee.tenant, create_employee.attrs;
    end if;
  end;
  begin
    v_status := coalesce(create_employee.attrs ->> 'status', case when (create_employee.attrs ->> 'startDate')::date > current_date then 'preboarding' else 'active' end);
    if v_status = 'offboarded' then
      raise exception 'create the employee, then offboard them' using errcode = '22023', hint = 'EMPLOYEE_STATUS_INVALID';
    end if;
    insert into "better_supabase"."employees" ("tenant_id", "name", "email", "user_id", "job_title", "team_id", "manager_id", "employment_type", "start_date", "end_date", "status", "origin_type", "origin_id", "created_by")
    values (create_employee.tenant, trim(create_employee.attrs -> 'name' #>> '{}'), lower(nullif(trim(create_employee.attrs -> 'email' #>> '{}'), '')), (create_employee.attrs -> 'userId' #>> '{}')::uuid, nullif(trim(create_employee.attrs -> 'jobTitle' #>> '{}'), ''), (create_employee.attrs -> 'teamId' #>> '{}')::uuid, (create_employee.attrs -> 'managerId' #>> '{}')::uuid, coalesce(nullif(trim(create_employee.attrs -> 'employmentType' #>> '{}'), ''), (array['employee', 'contractor', 'intern', 'temporary']::text[])[1]), (create_employee.attrs -> 'startDate' #>> '{}')::date, (create_employee.attrs -> 'endDate' #>> '{}')::date, v_status, create_employee.attrs -> 'origin' ->> 'type', create_employee.attrs -> 'origin' ->> 'id', auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'that user is already an employee of this organization' using errcode = '23505', hint = 'EMPLOYEE_USER_TAKEN';
    when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
      raise exception 'an employee field has an invalid value' using errcode = '22023', hint = 'EMPLOYEE_ATTRS_INVALID';
  end;
  if not (v_row."employment_type" = any (array['employee', 'contractor', 'intern', 'temporary']::text[])) then
    raise exception 'unknown employment type' using errcode = '22023', hint = 'EMPLOYEE_TYPE_INVALID';
  end if;
  if v_row."user_id" is not null and not exists (
    select 1 from "public"."memberships" m
    where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."user_id"
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'EMPLOYEE_USER_NOT_MEMBER';
  end if;
  if v_row."user_id" is not null and not ((auth.role() = 'service_role') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'employees.read_sensitive'), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'employees.read_sensitive'), false))) then
    raise exception 'linking an employee to an account needs the sensitive read permission' using errcode = '42501', hint = 'EMPLOYEE_LINK_FORBIDDEN';
  end if;
  if v_row."origin_id" is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_row."origin_type", v_row."origin_id", 'employee', v_row."id"::text, null, 'lineage', null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'employee', v_row."id"::text, v_row."origin_type", v_row."origin_id", auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'employee' and x."source_id" = v_row."id"::text
    );
  end if;
  perform "better_supabase".emit_event('employee.created', jsonb_build_object('organizationId', v_row."tenant_id", 'employeeId', v_row."id", 'subjectType', 'employee', 'subjectId', v_row."id"::text, 'name', v_row."name", 'userId', v_row."user_id", 'managerId', v_row."manager_id", 'status', v_row."status"), 'employees/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/employees');
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_employee_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return to_jsonb(v_row);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_invoice (
  tenant uuid,
  attrs  jsonb,
  lines  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."invoices";
  v_company_type text := coalesce(create_invoice.attrs -> 'company' ->> 'type', 'company');
  v_company_id text := create_invoice.attrs -> 'company' ->> 'id';
  v_contact_type text := coalesce(create_invoice.attrs -> 'contact' ->> 'type', 'person');
  v_contact_id text := create_invoice.attrs -> 'contact' ->> 'id';
  v_terms jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', create_invoice.tenant, case when create_invoice.attrs ->> 'direction' = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false)) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if nullif(trim(create_invoice.attrs ->> 'title'), '') is null then
    raise exception 'an invoice needs a title' using errcode = '23502', hint = 'INVOICE_ATTRS_INVALID';
  end if;
  if create_invoice.attrs ->> 'purchaseOrderId' is not null then
    if create_invoice.attrs ->> 'direction' is distinct from 'purchase' then
      raise exception 'only a purchase bill refers to a purchase order' using errcode = '22023', hint = 'INVOICE_PURCHASE_ORDER_INVALID';
    end if;
    if not exists (select 1 from "better_supabase"."purchase_orders" y where y."id"::text = (create_invoice.attrs ->> 'purchaseOrderId') and y."tenant_id" = create_invoice.tenant) then
      raise exception 'no such purchase order in this organization' using errcode = 'P0002', hint = 'INVOICE_PURCHASE_ORDER_NOT_FOUND';
    end if;
  end if;
  if create_invoice.attrs ? 'dimensions' and jsonb_typeof(create_invoice.attrs -> 'dimensions') not in ('object', 'null') then
    raise exception 'dimensions is an object of dimension keys and value codes' using errcode = '22023', hint = 'INVOICE_ATTRS_INVALID';
  end if;
  if v_company_id is not null and not (case v_company_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_company_id)::uuid and s."id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_company_type, v_company_id, 'read')) then
    raise exception 'the company is unknown or not readable in this organization' using errcode = '42501', hint = 'INVOICE_COMPANY_FORBIDDEN';
  end if;
  if v_contact_id is not null and not (case v_contact_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_contact_id)::uuid and s."id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_contact_type, v_contact_id, 'read')) then
    raise exception 'the contact is unknown or not readable in this organization' using errcode = '42501', hint = 'INVOICE_CONTACT_FORBIDDEN';
  end if;
  v_terms := "better_supabase"."resolve_payment_terms"(create_invoice.tenant, nullif(create_invoice.attrs ->> 'paymentTermsId', '')::uuid, v_company_id, coalesce(create_invoice.attrs ->> 'direction', 'sales'));
  if create_invoice.attrs ->> 'paymentTermsId' is not null and v_terms is null then
    raise exception 'no such payment terms in this organization' using errcode = 'P0002', hint = 'INVOICE_PAYMENT_TERMS_NOT_FOUND';
  end if;
  begin
    insert into "better_supabase"."invoices" ("tenant_id", "title", "company_type", "company_id", "contact_type", "contact_id", "currency",
      "terms_days", "note", "origin_type", "origin_id", "deposit_bps", "deposit_amount", "discount_bps", "discount_amount", "prices_include_tax", "direction", "supplier_reference", "purchase_order_id", "dimensions", "buyer_reference", "order_reference", "payment_terms_id", "created_by")
    values (create_invoice.tenant, trim(create_invoice.attrs ->> 'title'),
      case when v_company_id is null then null else v_company_type end, v_company_id,
      case when v_contact_id is null then null else v_contact_type end, v_contact_id,
      upper(coalesce(create_invoice.attrs ->> 'currency', 'EUR')), case when create_invoice.attrs ? 'termsDays' then (create_invoice.attrs ->> 'termsDays')::integer else coalesce((v_terms ->> 'days')::integer, 30) end,
      create_invoice.attrs ->> 'note', create_invoice.attrs -> 'origin' ->> 'type', create_invoice.attrs -> 'origin' ->> 'id',
      (create_invoice.attrs ->> 'depositBps')::integer, (create_invoice.attrs ->> 'depositAmount')::bigint, coalesce((create_invoice.attrs ->> 'discountBps')::integer, 0), coalesce((create_invoice.attrs ->> 'discountAmount')::bigint, 0), coalesce((create_invoice.attrs ->> 'pricesIncludeTax')::boolean, false), coalesce(create_invoice.attrs ->> 'direction', 'sales'), nullif(trim(create_invoice.attrs ->> 'supplierReference'), ''), (create_invoice.attrs ->> 'purchaseOrderId')::uuid, coalesce(nullif(create_invoice.attrs -> 'dimensions', 'null'::jsonb), '{}'::jsonb), nullif(trim(create_invoice.attrs ->> 'buyerReference'), ''), nullif(trim(create_invoice.attrs ->> 'orderReference'), ''), (v_terms ->> 'id')::uuid, auth.uid())
    returning * into v_row;
  exception when check_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'an invoice field has an invalid value' using errcode = '22023', hint = 'INVOICE_ATTRS_INVALID';
  end;
  if create_invoice.lines is not null then
    perform "better_supabase"."set_invoice_lines"(v_row."id", create_invoice.lines);
  end if;
  if v_row."origin_id" is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_row."origin_type", v_row."origin_id"::text, 'invoice', v_row."id"::text, create_invoice.attrs #> '{origin,lines}', case when create_invoice.attrs #> '{origin,lines}' is null then 'lineage' else 'copy' end, null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'invoice', v_row."id"::text, v_row."origin_type", v_row."origin_id"::text, auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'invoice' and x."source_id" = v_row."id"::text
    );
  end if;

  if v_row."purchase_order_id" is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'purchase_order', v_row."purchase_order_id"::text, 'invoice', v_row."id"::text, null, 'lineage', null);
  end if;
  perform "better_supabase".emit_event('invoice.created', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  return (select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) from "better_supabase"."invoices" x where x."id" = v_row."id");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_quote (
  tenant uuid,
  attrs  jsonb,
  lines  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_seq bigint;
  v_identifier text;
  v_row "better_supabase"."quotes";
  v_company_type text := coalesce(create_quote.attrs -> 'company' ->> 'type', 'company');
  v_company_id text := create_quote.attrs -> 'company' ->> 'id';
  v_contact_type text := coalesce(create_quote.attrs -> 'contact' ->> 'type', 'person');
  v_contact_id text := create_quote.attrs -> 'contact' ->> 'id';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', create_quote.tenant, 'quotes.write'), false)) then
    raise exception 'not allowed to change quotes' using errcode = '42501', hint = 'QUOTE_FORBIDDEN';
  end if;
  if nullif(trim(create_quote.attrs ->> 'title'), '') is null then
    raise exception 'a quote needs a title' using errcode = '23502', hint = 'QUOTE_ATTRS_INVALID';
  end if;
  if v_company_id is not null and not (case v_company_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_company_id)::uuid and s."id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_company_type, v_company_id, 'read')) then
    raise exception 'the company is unknown or not readable in this organization' using errcode = '42501', hint = 'QUOTE_COMPANY_FORBIDDEN';
  end if;
  if v_contact_id is not null and not (case v_contact_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_contact_id)::uuid and s."id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_quote.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_contact_type, v_contact_id, 'read')) then
    raise exception 'the contact is unknown or not readable in this organization' using errcode = '42501', hint = 'QUOTE_CONTACT_FORBIDDEN';
  end if;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'quote' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_identifier := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'quote' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_identifier from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."quotes" x where x."tenant_id" = create_quote.tenant and x."number" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_identifier, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_quote.tenant::text || ':quote', 0));
      select coalesce(max(x."number"), 0) + 1 into v_seq from "better_supabase"."quotes" x where x."tenant_id" = create_quote.tenant;
      v_identifier := 'Q-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_quote.tenant::text || ':quote', 0));
  select coalesce(max(x."number"), 0) + 1 into v_seq from "better_supabase"."quotes" x where x."tenant_id" = create_quote.tenant;
  v_identifier := 'Q-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."quotes" ("tenant_id", "number", "identifier", "title", "company_type", "company_id", "contact_type", "contact_id",
      "owner_id", "currency", "valid_until", "terms", "note", "origin_type", "origin_id", "prices_include_tax", "discount_bps", "discount_amount", "deposit_bps", "deposit_amount", "deposit_required", "created_by")
    values (create_quote.tenant, v_seq, v_identifier, trim(create_quote.attrs ->> 'title'),
      case when v_company_id is null then null else v_company_type end, v_company_id,
      case when v_contact_id is null then null else v_contact_type end, v_contact_id,
      coalesce((create_quote.attrs ->> 'ownerId')::uuid, auth.uid()), upper(coalesce(create_quote.attrs ->> 'currency', 'EUR')),
      coalesce((create_quote.attrs ->> 'validUntil')::date, current_date + 30),
      create_quote.attrs ->> 'terms', create_quote.attrs ->> 'note',
      create_quote.attrs -> 'origin' ->> 'type', create_quote.attrs -> 'origin' ->> 'id',
      coalesce((create_quote.attrs ->> 'pricesIncludeTax')::boolean, false), coalesce((create_quote.attrs ->> 'discountBps')::integer, 0), coalesce((create_quote.attrs ->> 'discountAmount')::bigint, 0), (create_quote.attrs ->> 'depositBps')::integer, (create_quote.attrs ->> 'depositAmount')::bigint, coalesce((create_quote.attrs ->> 'depositRequired')::boolean, false), auth.uid())
    returning * into v_row;
  exception when check_violation or invalid_text_representation or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote field has an invalid value' using errcode = '22023', hint = 'QUOTE_ATTRS_INVALID';
  end;
  if v_row."deposit_bps" is not null and v_row."deposit_amount" is not null then
    raise exception 'a deposit is a share (depositBps) or an amount (depositAmount), not both' using errcode = '22023', hint = 'QUOTE_ATTRS_INVALID';
  end if;
  if create_quote.lines is not null then
    perform "better_supabase"."set_quote_lines"(v_row."id", create_quote.lines);
  end if;
  if v_row."origin_id" is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_row."origin_type", v_row."origin_id", 'quote', v_row."id"::text, null, 'lineage', null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'quote', v_row."id"::text, v_row."origin_type", v_row."origin_id", auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'quote' and x."source_id" = v_row."id"::text
    );
  end if;
  perform "better_supabase".emit_event('quote.created', jsonb_build_object('organizationId', v_row."tenant_id", 'quoteId', v_row."id", 'subjectType', 'quote', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'quotes/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/quotes');
  return (select (to_jsonb(x) - 'token_hash') || jsonb_build_object('number', x."number"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'discount_amount', x."discount_amount"::text, 'deposit_due', x."deposit_due"::text) || jsonb_build_object('lines', coalesce((select jsonb_agg(jsonb_build_object('position', ql."position", 'description', ql."description", 'quantity', ql."quantity", 'unitAmount', ql."unit_amount"::text, 'discountBps', ql."discount_bps", 'taxRateBps', ql."tax_rate_bps", 'taxCode', ql."tax_code", 'section', ql."section", 'optional', ql."optional", 'selected', ql."selected", 'periods', ql."periods", 'unit', ql."unit", 'discountKind', ql."discount_kind", 'taxCodeId', ql."tax_code_id", 'unitCost', ql."unit_cost"::text, 'discountAmount', ql."discount_amount"::text, 'costSource', ql."cost_source", 'locationId', ql."location_id", 'binId', ql."bin_id", 'billingParty', ql."billing_party", 'billingPartyId', ql."billing_party_id", 'billingAccountId', ql."billing_account_id", 'product', case when ql."product_type" is null then null else jsonb_build_object('type', ql."product_type", 'id', ql."product_id") end) order by ql."position") from "better_supabase"."quote_lines" ql where ql."parent_id" = x."id"), '[]'::jsonb), 'taxLines', coalesce((select jsonb_agg(jsonb_build_object('taxRateBps', tl."tax_rate_bps", 'taxCode', tl."tax_code", 'net', tl."net"::text, 'tax', tl."tax"::text, 'gross', tl."gross"::text, 'discount', tl."discount"::text) order by tl."tax_rate_bps", tl."tax_code" nulls first) from "better_supabase"."quote_tax_lines" tl where tl."parent_id" = x."id"), '[]'::jsonb)) from "better_supabase"."quotes" x where x."id" = v_row."id");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_invoice (
  invoice      uuid,
  lines        jsonb,
  note         text,
  fixed_number text  DEFAULT NULL::text,
  issued_on    date  DEFAULT NULL::date
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_original "better_supabase"."invoices";
  v_row "better_supabase"."invoices";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if credit_invoice.fixed_number is not null and better_supabase.import_run() is null then
    raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
  end if;
  select * into v_original from "better_supabase"."invoices" x where x."id" = credit_invoice.invoice;
  if v_original."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_original."tenant_id", case when v_original."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_original."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_original."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_original."id")) then
      raise exception 'you may not credit this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_original."kind" <> 'invoice' or v_original."status" not in ('issued', 'partially_paid', 'paid') then
    raise exception 'only an issued invoice is credited' using errcode = '55000', hint = 'INVOICE_NOT_CREDITABLE';
  end if;
  insert into "better_supabase"."invoices" ("tenant_id", "kind", "original_id", "title", "company_type", "company_id", "contact_type", "contact_id", legal_entity_id,
    "currency", "terms_days", "note", "prices_include_tax", "direction", "supplier_reference", "purchase_order_id", "dimensions", "buyer_reference", "order_reference", "created_by")
  values (v_original."tenant_id", 'credit_note', v_original."id", 'Credit for ' || coalesce(v_original."identifier", v_original."title"),
    v_original."company_type", v_original."company_id", v_original."contact_type", v_original."contact_id", v_original.legal_entity_id,
    v_original."currency", 0, nullif(trim(credit_invoice.note), ''), v_original."prices_include_tax", v_original."direction", v_original."supplier_reference", v_original."purchase_order_id", v_original."dimensions", v_original."buyer_reference", v_original."order_reference", auth.uid())
  returning * into v_row;
  if credit_invoice.lines is null then
    insert into "better_supabase"."invoice_lines" ("tenant_id", "parent_id", "product_type", "product_id", "description", "quantity", "unit_amount", "discount_bps", "tax_rate_bps", "tax_code", "tax_code_id", "unit_cost", "discount_amount", "cost_source", "location_id", "bin_id", "billing_party", "billing_party_id", "billing_account_id", "position", "unit")
    select x."tenant_id", v_row."id", x."product_type", x."product_id", x."description", x."quantity", x."unit_amount", x."discount_bps", x."tax_rate_bps", x."tax_code", x."tax_code_id", x."unit_cost", x."discount_amount", x."cost_source", x."location_id", x."bin_id", x."billing_party", x."billing_party_id", x."billing_account_id", x."position", x."unit"
    from "better_supabase"."invoice_lines" x where x."parent_id" = v_original."id";
  else
    perform "better_supabase"."set_invoice_lines"(v_row."id", credit_invoice.lines);
  end if;
  perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'invoice', v_original."id"::text, 'invoice', v_row."id"::text, null, 'lineage', null);
  perform "better_supabase".emit_event('invoice.created', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  if credit_invoice.fixed_number is not null then
    perform "better_supabase"."issue_invoice"(v_row."id", coalesce(credit_invoice.issued_on, current_date), null, null, credit_invoice.fixed_number);
  end if;
  return (select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) from "better_supabase"."invoices" x where x."id" = v_row."id");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_credentials()
  RETURNS TABLE (
    name     text,
    tbl      text,
    col      text,
    user_col text
  )
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select * from (values
    ('better_supabase.webhook_endpoints', '"better_supabase"."webhook_endpoints"', 'credential_ref', null::text),
    ('better_supabase.workflow_credentials', '"better_supabase"."workflow_credentials"', 'credential_ref', null::text),
    ('better_supabase.chat_installations', '"better_supabase"."chat_installations"', 'credential_ref', null::text),
    ('better_supabase.connector_servers', '"better_supabase"."connector_servers"', 'credential_ref', null::text),
    ('better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'credential_ref', 'user_id'),
    ('better_supabase.ai_provider_keys', '"better_supabase"."ai_provider_keys"', 'credential_ref', null::text),
    ('better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'credential_ref', 'user_id'),
    ('better_supabase.bank_connections', '"better_supabase"."bank_connections"', 'credential_ref', null::text),
    ('better_supabase.payment_accounts', '"better_supabase"."payment_accounts"', 'credential_ref', null::text),
    ('better_supabase.sync_connections', '"better_supabase"."sync_connections"', 'credential_ref', null::text),
    ('better_supabase.connections', '"better_supabase"."connections"', 'credential_ref', null::text)
  ) as c(name, tbl, col, user_col)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_tables()
  RETURNS TABLE (
    subject  text,
    name     text,
    tbl      text,
    col      text,
    purge    boolean,
    omit     text[],
    exported boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select t.subject, t.name, t.tbl, t.col, t.purge,
    t.omit || array(
      select a.attname::text
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(t.tbl)
        and a.attnum > 0
        and not a.attisdropped
        and a.attname ~* 'token|secret|_hash|password|api_key|license_key'
        and a.attname <> t.col
        and not a.attname = any(t.omit)
      order by a.attnum
    ) as omit,
    t.exported
  from (
  select * from (values
    ('user', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'actor_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('user', 'public.memberships', '"public"."memberships"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.platform_roles', '"better_supabase"."platform_roles"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.profiles', '"better_supabase"."profiles"', 'id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_suppressions', '"better_supabase"."notification_suppressions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.user_settings', '"better_supabase"."user_settings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.guests', '"better_supabase"."guests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attachments', '"better_supabase"."attachments"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.waitlist_entries', '"better_supabase"."waitlist_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.invite_code_redemptions', '"better_supabase"."invite_code_redemptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.announcement_dismissals', '"better_supabase"."announcement_dismissals"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.streams', '"better_supabase"."streams"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definition_grants', '"better_supabase"."workflow_definition_grants"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_members', '"better_supabase"."inbox_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_team_members', '"better_supabase"."inbox_team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_chat_participants', '"better_supabase"."ai_chat_participants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_links', '"better_supabase"."ai_chat_links"', 'created_by', true, array['salt']::text[], true),
    ('user', 'better_supabase.ai_messages', '"better_supabase"."ai_messages"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_pending_inputs', '"better_supabase"."ai_pending_inputs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_message_feedback', '"better_supabase"."ai_message_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_shares', '"better_supabase"."ai_chat_shares"', 'created_by', true, array['token_hash']::text[], true),
    ('user', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_steps', '"better_supabase"."ai_run_steps"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_harness_sessions', '"better_supabase"."ai_harness_sessions"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_suggestions', '"better_supabase"."ai_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memories', '"better_supabase"."memories"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agents', '"better_supabase"."agents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_ratings', '"better_supabase"."agent_ratings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.connector_sessions', '"better_supabase"."connector_sessions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.push_devices', '"better_supabase"."push_devices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.teams', '"better_supabase"."teams"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.team_members', '"better_supabase"."team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.status_history', '"better_supabase"."status_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.share_links', '"better_supabase"."share_links"', 'created_by', true, array['token_hash', 'password_hash']::text[], true),
    ('user', 'better_supabase.reminders', '"better_supabase"."reminders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bookings', '"better_supabase"."bookings"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.versions', '"better_supabase"."versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'trashed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reactions', '"better_supabase"."reactions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'approver', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'approver', true, array['token_hash']::text[], false),
    ('user', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.documents', '"better_supabase"."documents"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'actor', true, '{}'::text[], true),
    ('user', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.carts', '"better_supabase"."carts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.forms', '"better_supabase"."forms"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'respondent_id', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.signatures', '"better_supabase"."signatures"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_links', '"better_supabase"."identity_links"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_link_codes', '"better_supabase"."identity_link_codes"', 'user_id', true, '{}'::text[], false),
    ('user', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deals', '"better_supabase"."deals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.work_items', '"better_supabase"."work_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'holder_id', true, '{}'::text[], false),
    ('user', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.activities', '"better_supabase"."activities"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.quotes', '"better_supabase"."quotes"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employees', '"better_supabase"."employees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'reporter_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'notifier_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'appellant_id', true, '{}'::text[], true),
    ('user', 'better_supabase.reviews', '"better_supabase"."reviews"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.assets', '"better_supabase"."assets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_models', '"better_supabase"."score_models"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'saved_by', true, '{}'::text[], true),
    ('user', 'better_supabase.passes', '"better_supabase"."passes"', 'holder_id', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.leases', '"better_supabase"."leases"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pledges', '"better_supabase"."pledges"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.donations', '"better_supabase"."donations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'posted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shipments', '"better_supabase"."shipments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contracts', '"better_supabase"."contracts"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'collected_by', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.courses', '"better_supabase"."courses"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.conversations', '"better_supabase"."conversations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.messages', '"better_supabase"."messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'edited_by', true, '{}'::text[], true),
    ('user', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.channels', '"better_supabase"."channels"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sequences', '"better_supabase"."sequences"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.posts', '"better_supabase"."posts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'assessed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'from_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.observations', '"better_supabase"."observations"', 'performer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'read_by', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'performed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'appraisee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'calibrated_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'assignee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'opened_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'counted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.periods', '"better_supabase"."periods"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'satisfied_by', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commissions', '"better_supabase"."commissions"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referrals', '"better_supabase"."referrals"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'prescriber_id', true, '{}'::text[], true),
    ('user', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisories', '"better_supabase"."advisories"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.rentals', '"better_supabase"."rentals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payments', '"better_supabase"."payments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_links', '"better_supabase"."document_links"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'printed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reports', '"better_supabase"."reports"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calls', '"better_supabase"."calls"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'reported_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.connections', '"better_supabase"."connections"', 'user_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'tenant_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('organization', 'public.memberships', '"public"."memberships"', 'organization_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invitations', '"better_supabase"."invitations"', 'tenant_id', true, array['token_hash']::text[], true),
    ('organization', 'better_supabase.sign_in_policies', '"better_supabase"."sign_in_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.permission_overrides', '"better_supabase"."permission_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_sessions', '"better_supabase"."support_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_requests', '"better_supabase"."support_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.outbox_events', '"better_supabase"."outbox_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_events', '"better_supabase"."notification_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_deliveries', '"better_supabase"."notification_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_delivery_events', '"better_supabase"."notification_delivery_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.webhook_endpoints', '"better_supabase"."webhook_endpoints"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.webhook_endpoint_secrets', '"better_supabase"."webhook_endpoint_secrets"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.webhook_deliveries', '"better_supabase"."webhook_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incoming_webhooks', '"better_supabase"."incoming_webhooks"', 'tenant', true, array['token_hash', 'secret', 'secret_id', 'previous_secret', 'previous_secret_id']::text[], true),
    ('organization', 'better_supabase.api_keys', '"better_supabase"."api_keys"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.organization_settings', '"better_supabase"."organization_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_counters', '"better_supabase"."usage_counters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_events', '"better_supabase"."usage_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_distinct', '"better_supabase"."usage_distinct"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_billed_periods', '"better_supabase"."usage_billed_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_quotas', '"better_supabase"."usage_quotas"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_native_subscriptions', '"better_supabase"."billing_native_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_customers', '"better_supabase"."billing_customers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_subscriptions', '"better_supabase"."billing_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_grants', '"better_supabase"."drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drive_grants', '"better_supabase"."drive_drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_node_texts', '"better_supabase"."drive_node_texts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guests', '"better_supabase"."guests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guest_grants', '"better_supabase"."guest_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.comment_tasks', '"better_supabase"."comment_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachments', '"better_supabase"."attachments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_document_types', '"better_supabase"."attachment_document_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.retention_policies', '"better_supabase"."retention_policies"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.retention_log', '"better_supabase"."retention_log"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.data_subject_requests', '"better_supabase"."data_subject_requests"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retention_settings', '"better_supabase"."fiscal_retention_settings"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retained', '"better_supabase"."fiscal_retained"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_archive', '"better_supabase"."fiscal_archive"', 'tenant_id', false, '{}'::text[], false),
    ('organization', 'better_supabase.sso_domains', '"better_supabase"."sso_domains"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sso_providers', '"better_supabase"."sso_providers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_groups', '"better_supabase"."scim_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_group_roles', '"better_supabase"."scim_group_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_steps', '"better_supabase"."enrollment_steps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invite_codes', '"better_supabase"."invite_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.streams', '"better_supabase"."streams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_credentials', '"better_supabase"."workflow_credentials"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.chat_installations', '"better_supabase"."chat_installations"', 'tenant_id', false, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.inboxes', '"better_supabase"."inboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_teams', '"better_supabase"."inbox_teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversations', '"better_supabase"."inbox_conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversation_events', '"better_supabase"."inbox_conversation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_details', '"better_supabase"."inbox_message_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_deliveries', '"better_supabase"."inbox_message_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_inbound_events', '"better_supabase"."inbox_inbound_events"', 'tenant_id', true, array['headers']::text[], true),
    ('organization', 'better_supabase.inbox_message_templates', '"better_supabase"."inbox_message_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'tenant_id', true, array['search_tsv']::text[], true),
    ('organization', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_policies', '"better_supabase"."ai_tool_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_document_reviews', '"better_supabase"."knowledge_document_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collections', '"better_supabase"."knowledge_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memories', '"better_supabase"."memories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agents', '"better_supabase"."agents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_versions', '"better_supabase"."agent_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connector_servers', '"better_supabase"."connector_servers"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_cache_entries', '"better_supabase"."ai_cache_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_provider_keys', '"better_supabase"."ai_provider_keys"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_batch_items', '"better_supabase"."ai_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_sequences', '"better_supabase"."number_sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_rules', '"better_supabase"."number_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.teams', '"better_supabase"."teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.team_members', '"better_supabase"."team_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tags', '"better_supabase"."tags"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.taggings', '"better_supabase"."taggings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_history', '"better_supabase"."status_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_stages', '"better_supabase"."status_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_lifecycles', '"better_supabase"."subject_lifecycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_definitions', '"better_supabase"."field_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_values', '"better_supabase"."field_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.share_links', '"better_supabase"."share_links"', 'tenant_id', true, array['token_hash', 'password_hash']::text[], true),
    ('organization', 'better_supabase.recurrence_rules', '"better_supabase"."recurrence_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reminders', '"better_supabase"."reminders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_records', '"better_supabase"."import_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_chunks', '"better_supabase"."import_chunks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.import_pulls', '"better_supabase"."import_pulls"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.import_mappings', '"better_supabase"."import_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_dry_run_keys', '"better_supabase"."import_dry_run_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shared_views', '"better_supabase"."shared_views"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.relations', '"better_supabase"."relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.products', '"better_supabase"."products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_options', '"better_supabase"."product_options"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_option_values', '"better_supabase"."product_option_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variants', '"better_supabase"."product_variants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_values', '"better_supabase"."product_variant_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_price_lists', '"better_supabase"."catalog_price_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_prices', '"better_supabase"."product_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_categories', '"better_supabase"."catalog_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_categories', '"better_supabase"."product_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_collections', '"better_supabase"."product_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_products', '"better_supabase"."collection_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_storefronts', '"better_supabase"."catalog_storefronts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channels', '"better_supabase"."catalog_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channel_products', '"better_supabase"."catalog_channel_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_translations', '"better_supabase"."product_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_translations', '"better_supabase"."product_variant_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_media', '"better_supabase"."product_media"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_identifiers', '"better_supabase"."product_identifiers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_relations', '"better_supabase"."product_relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_items', '"better_supabase"."supplier_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_item_mappings', '"better_supabase"."supplier_item_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_groups', '"better_supabase"."discount_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_group_parties', '"better_supabase"."discount_group_parties"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_rules', '"better_supabase"."discount_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.search_documents', '"better_supabase"."search_documents"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.metric_points', '"better_supabase"."metric_points"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.calendars', '"better_supabase"."calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_event_alarms', '"better_supabase"."calendar_event_alarms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resources', '"better_supabase"."booking_resources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_availability', '"better_supabase"."booking_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_exceptions', '"better_supabase"."booking_exceptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_services', '"better_supabase"."booking_services"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bookings', '"better_supabase"."bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_seats', '"better_supabase"."booking_seats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resource_links', '"better_supabase"."booking_resource_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_policies', '"better_supabase"."booking_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_charges', '"better_supabase"."booking_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.versions', '"better_supabase"."versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reactions', '"better_supabase"."reactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reaction_scores', '"better_supabase"."reaction_scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'tenant_id', true, array['token_hash']::text[], false),
    ('organization', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.documents', '"better_supabase"."documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_snapshots', '"better_supabase"."document_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_transactions', '"better_supabase"."ledger_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_entries', '"better_supabase"."ledger_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_balances', '"better_supabase"."ledger_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_holds', '"better_supabase"."ledger_holds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_locations', '"better_supabase"."inventory_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_levels', '"better_supabase"."stock_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_reservations', '"better_supabase"."stock_reservations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfers', '"better_supabase"."stock_transfers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfer_lines', '"better_supabase"."stock_transfer_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_orders', '"better_supabase"."purchase_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_lines', '"better_supabase"."purchase_order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_tax_lines', '"better_supabase"."purchase_order_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisitions', '"better_supabase"."purchase_requisitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisition_lines', '"better_supabase"."purchase_requisition_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipts', '"better_supabase"."inventory_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipt_lines', '"better_supabase"."inventory_receipt_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_items', '"better_supabase"."stock_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_bins', '"better_supabase"."stock_bins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lots', '"better_supabase"."stock_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_serials', '"better_supabase"."stock_serials"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_buckets', '"better_supabase"."stock_buckets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_allocations', '"better_supabase"."stock_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_counts', '"better_supabase"."stock_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_count_lines', '"better_supabase"."stock_count_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.carts', '"better_supabase"."carts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_lines', '"better_supabase"."cart_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_shipping_rates', '"better_supabase"."order_shipping_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.orders', '"better_supabase"."orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_lines', '"better_supabase"."order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_payments', '"better_supabase"."order_payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillments', '"better_supabase"."order_fulfillments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillment_lines', '"better_supabase"."order_fulfillment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_returns', '"better_supabase"."order_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_return_lines', '"better_supabase"."order_return_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_refunds', '"better_supabase"."order_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotions', '"better_supabase"."promotions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_codes', '"better_supabase"."promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_promotion_codes', '"better_supabase"."cart_promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_redemptions', '"better_supabase"."promotion_redemptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_discounts', '"better_supabase"."document_discounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forms', '"better_supabase"."forms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_answer_keys', '"better_supabase"."form_answer_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signatures', '"better_supabase"."signatures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.service_principals', '"better_supabase"."service_principals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.templates', '"better_supabase"."templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_applications', '"better_supabase"."template_applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedule_runs', '"better_supabase"."template_schedule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_kinds', '"better_supabase"."case_kinds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cases', '"better_supabase"."cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_actions', '"better_supabase"."case_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deals', '"better_supabase"."deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_contacts', '"better_supabase"."deal_contacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_lines', '"better_supabase"."deal_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_openings', '"better_supabase"."job_openings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.applications', '"better_supabase"."applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.interviews', '"better_supabase"."interviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_knockout_questions', '"better_supabase"."job_knockout_questions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_knockout_answers', '"better_supabase"."application_knockout_answers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_retention', '"better_supabase"."application_retention"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_items', '"better_supabase"."work_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.work_item_specification_lines', '"better_supabase"."work_item_specification_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_material_lines', '"better_supabase"."work_item_material_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_projects', '"better_supabase"."work_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iterations', '"better_supabase"."iterations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.milestones', '"better_supabase"."milestones"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_cadences', '"better_supabase"."iteration_cadences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_snapshots', '"better_supabase"."iteration_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipelines', '"better_supabase"."pipelines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stages', '"better_supabase"."pipeline_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_transitions', '"better_supabase"."pipeline_transitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.companies', '"better_supabase"."companies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.people', '"better_supabase"."people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.company_people', '"better_supabase"."company_people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_terms', '"better_supabase"."payment_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_delivery_preferences', '"better_supabase"."document_delivery_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.person_identities', '"better_supabase"."person_identities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_locations', '"better_supabase"."party_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_bank_accounts', '"better_supabase"."party_bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_channels', '"better_supabase"."party_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activities', '"better_supabase"."activities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activity_subjects', '"better_supabase"."activity_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternative_sets', '"better_supabase"."quote_alternative_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternatives', '"better_supabase"."quote_alternatives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_groups', '"better_supabase"."quote_line_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_terms', '"better_supabase"."quote_line_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quotes', '"better_supabase"."quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_lines', '"better_supabase"."quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_versions', '"better_supabase"."quote_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_version_lines', '"better_supabase"."quote_version_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_tax_lines', '"better_supabase"."quote_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoices', '"better_supabase"."invoices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_lines', '"better_supabase"."invoice_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_charges', '"better_supabase"."invoice_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_levels', '"better_supabase"."invoice_dunning_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_runs', '"better_supabase"."invoice_dunning_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_run_items', '"better_supabase"."invoice_dunning_run_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_history', '"better_supabase"."invoice_dunning_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_allocations', '"better_supabase"."invoice_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_open_items', '"better_supabase"."invoice_open_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_line_sources', '"better_supabase"."invoice_line_sources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approval_levels', '"better_supabase"."invoice_approval_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approvals', '"better_supabase"."invoice_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_endpoints', '"better_supabase"."e_invoice_endpoints"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_deliveries', '"better_supabase"."e_invoice_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_policies', '"better_supabase"."sla_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_calendars', '"better_supabase"."sla_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_escalations', '"better_supabase"."sla_escalations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_clocks', '"better_supabase"."sla_clocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.goals', '"better_supabase"."goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employees', '"better_supabase"."employees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_contracts', '"better_supabase"."employee_contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collection_entries', '"better_supabase"."subject_collection_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hostnames', '"better_supabase"."hostnames"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_items', '"better_supabase"."moderation_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_actions', '"better_supabase"."moderation_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_statements', '"better_supabase"."moderation_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reviews', '"better_supabase"."reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.review_stats', '"better_supabase"."review_stats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_types', '"better_supabase"."leave_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automations', '"better_supabase"."automations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_versions', '"better_supabase"."automation_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_evaluations', '"better_supabase"."automation_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_occurrences', '"better_supabase"."automation_occurrences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_locations', '"better_supabase"."asset_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assets', '"better_supabase"."assets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_assignments', '"better_supabase"."asset_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicles', '"better_supabase"."asset_vehicles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_depreciations', '"better_supabase"."asset_depreciations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_models', '"better_supabase"."score_models"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scores', '"better_supabase"."scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.passes', '"better_supabase"."passes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pass_check_ins', '"better_supabase"."pass_check_ins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rates', '"better_supabase"."time_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_invoice_entries', '"better_supabase"."time_invoice_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_card_debits', '"better_supabase"."hours_card_debits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approval_entries', '"better_supabase"."hours_approval_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charge_rules', '"better_supabase"."billing_charge_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charges', '"better_supabase"."billing_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leases', '"better_supabase"."leases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lease_charges', '"better_supabase"."lease_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_categories', '"better_supabase"."expense_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_lines', '"better_supabase"."expense_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_funds', '"better_supabase"."donation_funds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pledges', '"better_supabase"."pledges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_receipts', '"better_supabase"."donation_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donations', '"better_supabase"."donations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_stops', '"better_supabase"."dispatch_route_stops"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_phases', '"better_supabase"."work_order_phases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_dependencies', '"better_supabase"."work_order_dependencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipments', '"better_supabase"."shipments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_packages', '"better_supabase"."shipment_packages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_tracking_events', '"better_supabase"."shipment_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_lines', '"better_supabase"."shipment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.intrastat_lines', '"better_supabase"."intrastat_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contracts', '"better_supabase"."contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_obligations', '"better_supabase"."contract_obligations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_frameworks', '"better_supabase"."control_frameworks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.controls', '"better_supabase"."controls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.evidence_tasks', '"better_supabase"."evidence_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.compliance_policies', '"better_supabase"."compliance_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_components', '"better_supabase"."incident_status_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_component_history', '"better_supabase"."incident_status_component_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incidents', '"better_supabase"."incidents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_impacts', '"better_supabase"."incident_impacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortems', '"better_supabase"."incident_postmortems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortem_actions', '"better_supabase"."incident_postmortem_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_profiles', '"better_supabase"."incident_regulatory_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_pages', '"better_supabase"."incident_status_pages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.courses', '"better_supabase"."courses"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_modules', '"better_supabase"."course_modules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lessons', '"better_supabase"."course_lessons"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversations', '"better_supabase"."conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.messages', '"better_supabase"."messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_record_mentions', '"better_supabase"."message_record_mentions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_summaries', '"better_supabase"."thread_summaries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.channels', '"better_supabase"."channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timeline_entries', '"better_supabase"."timeline_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.mail_threads', '"better_supabase"."mail_threads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_messages', '"better_supabase"."mail_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracked_links', '"better_supabase"."mail_tracked_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracking_events', '"better_supabase"."mail_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_thread_subjects', '"better_supabase"."mail_thread_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segments', '"better_supabase"."segments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segment_members', '"better_supabase"."segment_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queues', '"better_supabase"."assignment_queues"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignments', '"better_supabase"."assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrichments', '"better_supabase"."enrichments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshots', '"better_supabase"."forecast_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshot_deals', '"better_supabase"."forecast_snapshot_deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_changes', '"better_supabase"."field_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sequences', '"better_supabase"."sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lead_score_checks', '"better_supabase"."lead_score_checks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.posts', '"better_supabase"."posts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_types', '"better_supabase"."qualification_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_requirements', '"better_supabase"."qualification_requirements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualifications', '"better_supabase"."qualifications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_matrices', '"better_supabase"."risk_matrices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risks', '"better_supabase"."risks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_templates', '"better_supabase"."shift_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shifts', '"better_supabase"."shifts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_codes', '"better_supabase"."tax_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_rates', '"better_supabase"."tax_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_tax_lines', '"better_supabase"."invoice_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_returns', '"better_supabase"."tax_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eu_sales_list_lines', '"better_supabase"."eu_sales_list_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_vat_filings', '"better_supabase"."tax_vat_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_schedules', '"better_supabase"."accounting_recognition_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_rows', '"better_supabase"."accounting_recognition_rows"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_settings', '"better_supabase"."accounting_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_accounts', '"better_supabase"."accounting_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_account_roles', '"better_supabase"."accounting_account_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_setup', '"better_supabase"."accounting_posting_setup"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_gaps', '"better_supabase"."accounting_posting_gaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_rgs_mappings', '"better_supabase"."accounting_rgs_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_import_reports', '"better_supabase"."accounting_import_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_journals', '"better_supabase"."accounting_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_periods', '"better_supabase"."accounting_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entries', '"better_supabase"."accounting_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entry_lines', '"better_supabase"."accounting_entry_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimensions', '"better_supabase"."accounting_dimensions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_values', '"better_supabase"."accounting_dimension_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_defaults', '"better_supabase"."accounting_dimension_defaults"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_rules', '"better_supabase"."accounting_dimension_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_blocks', '"better_supabase"."accounting_dimension_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_rules', '"better_supabase"."accounting_allocation_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_targets', '"better_supabase"."accounting_allocation_targets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_runs', '"better_supabase"."accounting_allocation_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_settings', '"better_supabase"."accounting_consolidation_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entities', '"better_supabase"."accounting_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_accounts', '"better_supabase"."accounting_interentity_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_links', '"better_supabase"."accounting_interentity_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_rates', '"better_supabase"."accounting_consolidation_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_groups', '"better_supabase"."accounting_consolidation_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_members', '"better_supabase"."accounting_consolidation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_fx_rates', '"better_supabase"."accounting_fx_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_opening_balances', '"better_supabase"."accounting_opening_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budgets', '"better_supabase"."accounting_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budget_lines', '"better_supabase"."accounting_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_assignments', '"better_supabase"."acknowledgement_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_purposes', '"better_supabase"."consent_purposes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consents', '"better_supabase"."consents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_receipts', '"better_supabase"."consent_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observation_definitions', '"better_supabase"."observation_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observations', '"better_supabase"."observations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medications', '"better_supabase"."medications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_orders', '"better_supabase"."medication_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_administrations', '"better_supabase"."medication_administrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plans', '"better_supabase"."care_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_problems', '"better_supabase"."care_plan_problems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_goals', '"better_supabase"."care_plan_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_actions', '"better_supabase"."care_plan_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_programs', '"better_supabase"."inspection_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspections', '"better_supabase"."inspections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_findings', '"better_supabase"."inspection_findings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.boms', '"better_supabase"."boms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_centers', '"better_supabase"."work_centers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_operations', '"better_supabase"."bom_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_components', '"better_supabase"."bom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_orders', '"better_supabase"."production_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_order_operations', '"better_supabase"."production_order_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_consumptions', '"better_supabase"."production_consumptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lot_links', '"better_supabase"."stock_lot_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_accounts', '"better_supabase"."bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_rules', '"better_supabase"."bank_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_statements', '"better_supabase"."bank_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_transactions', '"better_supabase"."bank_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_matches', '"better_supabase"."bank_matches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_connections', '"better_supabase"."bank_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payment_batches', '"better_supabase"."payment_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_batch_items', '"better_supabase"."payment_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meetings', '"better_supabase"."meetings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_agenda_items', '"better_supabase"."meeting_agenda_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_decisions', '"better_supabase"."meeting_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_action_items', '"better_supabase"."meeting_action_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entities', '"better_supabase"."legal_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entity_settings', '"better_supabase"."legal_entity_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_products', '"better_supabase"."funding_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_awards', '"better_supabase"."funding_awards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_deliveries', '"better_supabase"."funding_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claims', '"better_supabase"."funding_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claim_lines', '"better_supabase"."funding_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_runs', '"better_supabase"."payroll_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plans', '"better_supabase"."maintenance_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plan_parts', '"better_supabase"."maintenance_plan_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meters', '"better_supabase"."maintenance_meters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_lines', '"better_supabase"."warranty_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_renditions', '"better_supabase"."dam_renditions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_templates', '"better_supabase"."document_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_text_blocks', '"better_supabase"."document_text_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rendered_documents', '"better_supabase"."rendered_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_methods', '"better_supabase"."lims_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_competencies', '"better_supabase"."appraisal_competencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_review_ratings', '"better_supabase"."appraisal_review_ratings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_goals', '"better_supabase"."appraisal_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lines', '"better_supabase"."pick_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.count_plans', '"better_supabase"."count_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.putaway_rules', '"better_supabase"."putaway_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bin_slots', '"better_supabase"."bin_slots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.variant_sizes', '"better_supabase"."variant_sizes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_lines', '"better_supabase"."rfq_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_suppliers', '"better_supabase"."rfq_suppliers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quote_lines', '"better_supabase"."rfq_quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tills', '"better_supabase"."tills"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_rules', '"better_supabase"."care_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.periods', '"better_supabase"."periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plans', '"better_supabase"."commission_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plan_versions', '"better_supabase"."commission_plan_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_plans', '"better_supabase"."commission_payout_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commissions', '"better_supabase"."commissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referrals', '"better_supabase"."referrals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_product_versions', '"better_supabase"."advisory_product_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sbom_components', '"better_supabase"."sbom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vulnerabilities', '"better_supabase"."vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisories', '"better_supabase"."advisories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_vulnerabilities', '"better_supabase"."advisory_vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_revisions', '"better_supabase"."advisory_revisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_versions', '"better_supabase"."prompt_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_labels', '"better_supabase"."prompt_labels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_datasets', '"better_supabase"."eval_datasets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_runs', '"better_supabase"."eval_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_policies', '"better_supabase"."guardrail_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_decisions', '"better_supabase"."guardrail_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_sets', '"better_supabase"."option_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_set_items', '"better_supabase"."option_set_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_rates', '"better_supabase"."rental_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rentals', '"better_supabase"."rentals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_lines', '"better_supabase"."rental_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_installments', '"better_supabase"."financing_installments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plans', '"better_supabase"."subscription_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plan_prices', '"better_supabase"."subscription_plan_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_lines', '"better_supabase"."subscription_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_periods', '"better_supabase"."subscription_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_events', '"better_supabase"."subscription_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_changes', '"better_supabase"."subscription_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_lots', '"better_supabase"."value_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_movements', '"better_supabase"."value_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_accounts', '"better_supabase"."payment_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payments', '"better_supabase"."payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_disputes', '"better_supabase"."payment_disputes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_links', '"better_supabase"."document_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reports', '"better_supabase"."reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_panels', '"better_supabase"."report_panels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connections', '"better_supabase"."sync_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.sync_id_maps', '"better_supabase"."sync_id_maps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_states', '"better_supabase"."sync_states"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.sync_connection_cursors', '"better_supabase"."sync_connection_cursors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connection_webhook_keys', '"better_supabase"."sync_connection_webhook_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_recipients', '"better_supabase"."campaign_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_conversions', '"better_supabase"."campaign_conversions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calls', '"better_supabase"."calls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.phone_numbers', '"better_supabase"."phone_numbers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.holiday_calendars', '"better_supabase"."holiday_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.public_holidays', '"better_supabase"."public_holidays"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_updates', '"better_supabase"."sick_leave_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rules', '"better_supabase"."time_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_lines', '"better_supabase"."time_rule_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_billing_methods', '"better_supabase"."project_billing_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_phase_fees', '"better_supabase"."project_phase_fees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budget_lines', '"better_supabase"."project_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_candidates', '"better_supabase"."duplicate_candidates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_merges', '"better_supabase"."duplicate_merges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connections', '"better_supabase"."connections"', 'tenant_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.connection_syncs', '"better_supabase"."connection_syncs"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.connection_mappings', '"better_supabase"."connection_mappings"', 'tenant_id', true, '{}'::text[], true)
  ) as t(subject, name, tbl, col, purge, omit, exported)
  ) as t(subject, name, tbl, col, purge, omit, exported)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.delete_invoice (
  invoice uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."invoices";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = delete_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not delete this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = delete_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft is deleted; void an issued invoice' using errcode = '55000', hint = 'INVOICE_NOT_DRAFT';
  end if;
  delete from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id";
  delete from "better_supabase"."invoice_lines" y where y."parent_id" = v_row."id";
  perform "better_supabase"."release_links_for"(v_row."tenant_id", 'invoice', v_row."id"::text, 'document deleted');
  delete from "better_supabase"."relations" y
  where y."kind" = 'created_from' and y."source_type" = 'invoice' and y."source_id" = v_row."id"::text;
  delete from "better_supabase"."invoices" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('invoice.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.document_links_check()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.document_neighbors (
  tenant    uuid,
  doc_type  text,
  doc_id    text,
  direction text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.document_readable (
  tenant   uuid,
  doc_type text,
  doc_id   text
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
begin
  if document_readable.doc_type = 'purchase_order' then
    return exists (select 1 from "better_supabase"."purchase_orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."purchase_orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'purchase_requisition' then
    return exists (select 1 from "better_supabase"."purchase_requisitions" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."purchase_requisitions")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'order' then
    return exists (select 1 from "better_supabase"."orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'time_entry' then
    return exists (select 1 from "better_supabase"."time_entries" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."time_entries")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'deal' then
    return exists (select 1 from "better_supabase"."deals" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."deals")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'work_item' then
    return exists (select 1 from "better_supabase"."work_items" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."work_items")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'quote' then
    return exists (select 1 from "better_supabase"."quotes" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."quotes")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'invoice' then
    return exists (select 1 from "better_supabase"."invoices" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."invoices")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'application' then
    return exists (select 1 from "better_supabase"."applications" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."applications")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'employee' then
    return exists (select 1 from "better_supabase"."employees" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."employees")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'work_order' then
    return exists (select 1 from "better_supabase"."work_orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."work_orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'shipment' then
    return exists (select 1 from "better_supabase"."shipments" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."shipments")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'contract' then
    return exists (select 1 from "better_supabase"."contracts" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."contracts")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'case' then
    return exists (select 1 from "better_supabase"."cases" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."cases")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'pick_list' then
    return exists (select 1 from "better_supabase"."pick_lists" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."pick_lists")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'rfq' then
    return exists (select 1 from "better_supabase"."rfqs" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."rfqs")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'payment' then
    return exists (select 1 from "better_supabase"."payments" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."payments")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  return coalesce((case document_readable.doc_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (document_readable.doc_id)::uuid and s."organization_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (document_readable.doc_id)::uuid and s."id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (document_readable.doc_id)::uuid and s."tenant_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (document_readable.doc_id)::uuid and s."organization_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (document_readable.doc_id)::uuid and s."organization_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (document_readable.doc_id)::uuid and s."organization_id" = better_supabase.try_column_type(document_readable.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(document_readable.doc_type, document_readable.doc_id, 'read')), false);
exception when insufficient_privilege then
  return false;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_document_lines (
  tenant      uuid,
  doc_type    text,
  doc_id      text,
  target_type text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not (get_document_lines.doc_type in ('purchase_order', 'purchase_requisition', 'order', 'time_entry', 'deal', 'work_item', 'quote', 'invoice', 'application', 'employee', 'work_order', 'shipment', 'contract', 'case', 'pick_list', 'rfq', 'payment')) then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if get_document_lines.doc_type = 'purchase_order' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity_ordered"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity_ordered"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity_ordered"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."purchase_order_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."purchase_order_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."purchase_order_lines")."purchase_order_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'purchase_requisition' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'order' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."order_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."order_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."order_lines")."order_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'time_entry' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'deal' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'work_item' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'quote' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."quote_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."parent_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."quote_lines")."parent_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'invoice' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."invoice_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."parent_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."invoice_lines")."parent_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'application' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'employee' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'work_order' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'shipment' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'contract' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'case' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'pick_list' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'rfq' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'payment' then
    return '[]'::jsonb;
  end if;
  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.hidden_document_types (
  tenant uuid
)
  RETURNS text[]
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_hidden text[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'messages.read'), false)) then
    v_hidden := v_hidden || array['message', 'conversation', 'channel'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'contacts.read'), false)) then
    v_hidden := v_hidden || array['company', 'person'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'deals.read'), false)) then
    v_hidden := v_hidden || array['deal'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'courses.read'), false)) then
    v_hidden := v_hidden || array['course'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'posts.read'), false)) then
    v_hidden := v_hidden || array['post'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'activities.read'), false)) then
    v_hidden := v_hidden || array['activity'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'quotes.read'), false)) then
    v_hidden := v_hidden || array['quote'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'tasks.read'), false)) then
    v_hidden := v_hidden || array['work_item', 'work_project'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'employees.read'), false)) then
    v_hidden := v_hidden || array['employee'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'ledger.read'), false)) then
    v_hidden := v_hidden || array['ledger_account'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'invoices.read'), false)) then
    v_hidden := v_hidden || array['invoice'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'catalog.read'), false)) then
    v_hidden := v_hidden || array['product', 'product_variant'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'rfqs.read'), false)) then
    v_hidden := v_hidden || array['rfq'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'tills.read'), false)) then
    v_hidden := v_hidden || array['till'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'orders.read'), false)) then
    v_hidden := v_hidden || array['order'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'calendar.read'), false)) then
    v_hidden := v_hidden || array['calendar_event'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'bookings.read'), false)) then
    v_hidden := v_hidden || array['booking'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'assets.read'), false)) then
    v_hidden := v_hidden || array['asset', 'asset_location'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'leases.read'), false)) then
    v_hidden := v_hidden || array['lease'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'rentals.read'), false)) then
    v_hidden := v_hidden || array['rental'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'financing.read'), false)) then
    v_hidden := v_hidden || array['financing_agreement'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'subscriptions.read'), false)) then
    v_hidden := v_hidden || array['subscription'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'stored_value.read'), false)) then
    v_hidden := v_hidden || array['value_wallet'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'expenses.read'), false)) then
    v_hidden := v_hidden || array['expense_report', 'expense_line'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'donations.read'), false)) then
    v_hidden := v_hidden || array['donation_fund'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'warranty.read'), false)) then
    v_hidden := v_hidden || array['warranty_claim'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'dispatch.read'), false)) then
    v_hidden := v_hidden || array['work_order'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'shipments.read'), false)) then
    v_hidden := v_hidden || array['shipment'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'contracts.read'), false)) then
    v_hidden := v_hidden || array['contract'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'compliance.read'), false)) then
    v_hidden := v_hidden || array['control', 'compliance_policy'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'qualifications.read'), false)) then
    v_hidden := v_hidden || array['qualification_type'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'risks.read'), false)) then
    v_hidden := v_hidden || array['risk'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'cases.read'), false)) then
    v_hidden := v_hidden || array['case'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'inspections.read'), false)) then
    v_hidden := v_hidden || array['inspection', 'inspection_program', 'inspection_finding'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'forms.read'), false)) then
    v_hidden := v_hidden || array['form'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'meetings.read'), false)) then
    v_hidden := v_hidden || array['meeting', 'meeting_decision'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'maintenance.read'), false)) then
    v_hidden := v_hidden || array['maintenance_plan'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'dam.read'), false)) then
    v_hidden := v_hidden || array['dam_usage_right'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'lims.read'), false)) then
    v_hidden := v_hidden || array['lims_sample'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'tax.read'), false)) then
    v_hidden := v_hidden || array['tax_code'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'manufacturing.read'), false)) then
    v_hidden := v_hidden || array['production_order', 'work_center'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'banking.read'), false)) then
    v_hidden := v_hidden || array['bank_account'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'care_plans.read'), false)) then
    v_hidden := v_hidden || array['care_plan'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'incidents.read'), false)) then
    v_hidden := v_hidden || array['incident'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'advisories.read'), false)) then
    v_hidden := v_hidden || array['advisory', 'advisory_product', 'vulnerability'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'content.read'), false)) then
    v_hidden := v_hidden || array['content_entry'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'documents.read'), false)) then
    v_hidden := v_hidden || array['document'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'customers.read'), false)) then
    v_hidden := v_hidden || array['customer'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'drive.read'), false)) then
    v_hidden := v_hidden || array['drive_node'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'hiring.read'), false)) then
    v_hidden := v_hidden || array['application'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'inventory.read'), false)) then
    v_hidden := v_hidden || array['purchase_order', 'purchase_requisition'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'time_entries.read'), false)) then
    v_hidden := v_hidden || array['time_entry'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'warehouse.read'), false)) then
    v_hidden := v_hidden || array['pick_list'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'payments.read'), false)) then
    v_hidden := v_hidden || array['payment'];
  end if;
  return v_hidden;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_contract (
  contract uuid,
  attrs    jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_contract record;
  v_attrs jsonb := coalesce(invoice_from_contract.attrs, '{}'::jsonb);
  v_amount bigint;
  v_left bigint;
  v_invoice jsonb;
begin
  select * into v_contract from "better_supabase"."contracts" x where x."id" = invoice_from_contract.contract for update;
  if not found or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))
    or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'invoices.write'), false)) then
    raise exception 'no such contract you can invoice' using errcode = 'P0002', hint = 'INVOICE_ORIGIN_NOT_FOUND';
  end if;
  if v_contract."status" <> 'active' then
    raise exception 'only an active contract is invoiced' using errcode = '55000', hint = 'INVOICE_CONTRACT_NOT_ACTIVE';
  end if;
  if v_attrs ->> 'amount' is not null and v_attrs ->> 'amount' !~ '^[0-9]{1,18}$' then
    raise exception 'amount is a whole number of minor units' using errcode = '22023', hint = 'INVOICE_CONTRACT_AMOUNT';
  end if;
  if upper(v_attrs ->> 'currency') is distinct from v_contract."currency" and v_attrs ->> 'currency' is not null and v_contract."currency" is not null then
    raise exception 'the amount is in another currency than the contract' using errcode = '22023', hint = 'INVOICE_CONTRACT_AMOUNT';
  end if;
  v_left := v_contract."value" * (coalesce(v_contract."renewed_count", 0) + 1) - coalesce((
    select sum(y."amount") from "better_supabase"."document_links" y
    where y."tenant_id" = v_contract."tenant_id" and y."source_type" = 'contract' and y."source_id" = v_contract."id"::text
      and y."target_type" = 'invoice' and y."released_at" is null), 0);
  v_amount := coalesce((v_attrs ->> 'amount')::bigint, v_left);
  if v_amount is null then
    raise exception 'this contract has no value; pass attrs.amount' using errcode = '22023', hint = 'INVOICE_CONTRACT_AMOUNT';
  end if;
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'the amount is more than the contract has left to bill' using errcode = '22023', hint = 'INVOICE_CONTRACT_AMOUNT';
  end if;
  v_invoice := "better_supabase"."create_invoice"(v_contract."tenant_id",
    jsonb_build_object('title', v_contract."title", 'currency', coalesce(v_contract."currency", v_attrs ->> 'currency')) || case when v_contract."counterparty_id" is null then '{}'::jsonb when v_contract."counterparty_type" = 'person' then jsonb_build_object('contact', jsonb_build_object('type', v_contract."counterparty_type", 'id', v_contract."counterparty_id")) else jsonb_build_object('company', jsonb_build_object('type', v_contract."counterparty_type", 'id', v_contract."counterparty_id")) end
      || (v_attrs - 'amount' - 'description' - 'taxRateBps' - 'currency' - 'origin'),
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', coalesce(nullif(trim(v_attrs ->> 'description'), ''), v_contract."title"),
      'quantity', 1, 'unitAmount', v_amount::text, 'taxRateBps', v_attrs -> 'taxRateBps'))));
  perform "better_supabase"."record_document_flow"(v_contract."tenant_id", 'contract', v_contract."id"::text, 'invoice', v_invoice ->> 'id', null, 'copy', v_amount);
  return v_invoice;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_order (
  order_id uuid,
  attrs    jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_attrs jsonb := coalesce(invoice_from_order.attrs, '{}'::jsonb);
  v_party jsonb;
begin
  select * into v_order from "better_supabase"."orders" x where x."id" = invoice_from_order.order_id for update;
  if not found or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'orders.read'), false)) then
    raise exception 'no such order you can invoice' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
  end if;
  v_party := coalesce(case when v_order."buyer" ->> 'id' is not null and v_order."buyer" ->> 'type' is not null then v_order."buyer" - 'name' end, v_attrs -> 'party');
  if v_party is null then
    select coalesce(case when q."company_id" is not null then jsonb_build_object('type', q."company_type", 'id', q."company_id") end, case when q."contact_id" is not null then jsonb_build_object('type', q."contact_type", 'id', q."contact_id") end) into v_party
    from "better_supabase"."quotes" q
    where q."tenant_id" = v_order."tenant_id" and q."id" = better_supabase.try_column_type(coalesce(v_order."quote_id"::text, case when v_order."origin_type" = 'quote' then v_order."origin_id" end), (null::"better_supabase"."quotes")."id");
  end if;
  if v_party is null then
    raise exception 'this order names no buyer; pass attrs.party' using errcode = '22023', hint = 'INVOICE_SOURCE_PARTY';
  end if;
  if exists (
    select 1 from "better_supabase"."document_links" a join "better_supabase"."document_links" b on b."tenant_id" = a."tenant_id" and b."source_type" = a."source_type" and b."source_id" = a."source_id"
    join "better_supabase"."invoices" y on y."id" = better_supabase.try_column_type(b."target_id", (null::"better_supabase"."invoices")."id")
    where a."tenant_id" = v_order."tenant_id" and a."target_type" = 'order' and a."target_id" = v_order."id"::text
      and a."source_type" = 'quote' and b."target_type" = 'invoice'
      and a."released_at" is null and b."released_at" is null
      and y."status" <> 'void'
  ) then
    raise exception 'the quote this order came from has its own invoice; bill the rest with invoice_from_quote' using errcode = '55000', hint = 'INVOICE_SOURCE_BILLED';
  end if;
  return "better_supabase"."invoice_from_sources"(v_order."tenant_id", v_party,
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('type', 'order', 'id', v_order."id", 'lines', v_attrs -> 'lines'))),
    jsonb_strip_nulls(jsonb_build_object('title', v_attrs ->> 'title', 'attrs', v_attrs - 'party' - 'lines' - 'title')));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_purchase_order (
  purchase_order uuid,
  attrs          jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_attrs jsonb := coalesce(invoice_from_purchase_order.attrs, '{}'::jsonb);
  v_wanted jsonb := invoice_from_purchase_order.attrs -> 'lines';
  v_open jsonb;
  v_lines jsonb;
  v_taken jsonb;
  v_invoice jsonb;
begin
  select * into v_order from "better_supabase"."purchase_orders" x where x."id" = invoice_from_purchase_order.purchase_order for update;
  if not found or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'inventory.read'), false))
    or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'invoices.purchase'), false)) then
    raise exception 'no such purchase order you can bill' using errcode = 'P0002', hint = 'INVOICE_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if v_wanted is not null and (jsonb_typeof(v_wanted) <> 'array' or exists (
    select 1 from jsonb_array_elements(v_wanted) w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
      or coalesce(w ->> 'quantity', '') !~ '^[0-9]{1,12}([.][0-9]{1,6})?$' or (w ->> 'quantity')::numeric <= 0)) then
    raise exception 'lines is a list of { id, quantity } with a positive quantity' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  -- Per line: received less billed. A bill entered by hand has no link, so its
  -- quantity is spread over the product's lines in their order.
  with billed as (
    select z."product_id"::text as variant, sum(z."quantity") as quantity
    from "better_supabase"."invoice_lines" z join "better_supabase"."invoices" b on b."id" = z."parent_id"
    where b."purchase_order_id" = v_order."id" and b."kind" = 'invoice'
      and b."status" <> 'void'
    group by 1
  ), rows as (
    select y."id" as id, y."variant_id"::text as variant, least(y."quantity_received", y."quantity_ordered")::numeric as received,
      coalesce(sum(least(y."quantity_received", y."quantity_ordered")) over (partition by y."variant_id" order by y."id" rows between unbounded preceding and 1 preceding), 0)::numeric as earlier,
      coalesce((select sum(k."quantity") from "better_supabase"."document_links" k where k."source_type" = 'purchase_order' and k."source_line_id" = y."id"::text
        and k."target_type" = 'invoice' and k."released_at" is null), 0)::numeric as taken
    from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = v_order."id"
  )
  select coalesce(jsonb_object_agg(r.id, r.received - greatest(r.taken, least(r.received, greatest(coalesce(b.quantity, 0) - r.earlier, 0)))), '{}'::jsonb)
    into v_open
  from rows r left join billed b on b.variant = r.variant;
  if exists (select 1 from jsonb_array_elements(coalesce(v_wanted, '[]'::jsonb)) w
    where (w ->> 'quantity')::numeric > coalesce((v_open ->> (w ->> 'id'))::numeric, 0)) then
    raise exception 'a line is billed for more than was received and not yet billed' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  select jsonb_agg(jsonb_build_object('description', coalesce((select v."sku" from "better_supabase"."product_variants" v where v."id" = y."variant_id"), y."variant_id"::text),
      'quantity', q.quantity, 'unitAmount', y."unit_cost"::text, 'product', jsonb_build_object('type', 'product_variant', 'id', y."variant_id"::text), 'taxRateBps', y."tax_rate_bps", 'taxCode', y."tax_code") order by y."id"),
    jsonb_agg(jsonb_build_object('sourceLineId', y."id", 'quantity', q.quantity) order by y."id")
    into v_lines, v_taken
  from "better_supabase"."purchase_order_lines" y
  cross join lateral (
    select case when v_wanted is null then (v_open ->> y."id"::text)::numeric
      else (select sum((w ->> 'quantity')::numeric) from jsonb_array_elements(v_wanted) w where w ->> 'id' = y."id"::text) end as quantity
  ) q
  where y."purchase_order_id" = v_order."id" and q.quantity > 0;
  if v_lines is null then
    raise exception 'nothing was received that is not billed yet' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(v_order."tenant_id",
    jsonb_build_object('title', 'Purchase order' || coalesce(' ' || v_order."number"::text, ''), 'company', jsonb_build_object('type', v_order."supplier_type", 'id', v_order."supplier_id"))
      || (v_attrs - 'lines' - 'origin')
      || jsonb_build_object('direction', 'purchase', 'purchaseOrderId', v_order."id", 'currency', v_order."currency"),
    v_lines);
  perform "better_supabase"."record_document_flow"(v_order."tenant_id", 'purchase_order', v_order."id"::text, 'invoice', v_invoice ->> 'id', v_taken, 'copy', null);
  return v_invoice;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_quote (
  quote               uuid,
  deposit_bps         integer,
  deposit_amount      bigint  DEFAULT NULL::bigint,
  deposit_description text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quote "better_supabase"."quotes";
  v_row "better_supabase"."invoices";
  v_lines jsonb;
  v_taken jsonb;
  v_header jsonb := '{}'::jsonb;
begin
  select * into v_quote from "better_supabase"."quotes" x where x."id" = invoice_from_quote.quote;
  if v_quote."id" is null or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'invoices.write'), false)) then
    raise exception 'no such quote you can invoice' using errcode = 'P0002', hint = 'INVOICE_ORIGIN_NOT_FOUND';
  end if;
  if v_quote."status" <> 'accepted' then
    raise exception 'only an accepted quote is invoiced' using errcode = '55000', hint = 'INVOICE_QUOTE_NOT_ACCEPTED';
  end if;
  if (v_quote."variant_of" is not null or exists (select 1 from "better_supabase"."quotes" s where s."variant_of" = v_quote."id"))
    and not v_quote."is_selected" then
    raise exception 'this quote is one of several variants; select a variant first' using errcode = '55000', hint = 'QUOTE_VARIANT_NOT_SELECTED';
  end if;
  if invoice_from_quote.deposit_bps is not null and (invoice_from_quote.deposit_bps <= 0 or invoice_from_quote.deposit_bps >= 10000) then
    raise exception 'a deposit is between 0 and 100 percent' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_bps is not null and invoice_from_quote.deposit_amount is not null then
    raise exception 'a deposit is a share (deposit_bps) or an amount (deposit_amount), not both' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_amount is not null and (invoice_from_quote.deposit_amount <= 0 or invoice_from_quote.deposit_amount > v_quote."total") then
    raise exception 'a deposit amount is positive and at most the quote''s total' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_bps is null and invoice_from_quote.deposit_amount is null then
    select * into v_row from "better_supabase"."invoices" x
    where x."origin_type" = 'quote' and x."origin_id"::text = v_quote."id"::text
      and x."deposit_bps" is null and x."deposit_amount" is null and x."status" <> 'void' and x."kind" = 'invoice' and x."archived_at" is null and not (x."total" > 0 and x."credited_total" >= x."total")
    limit 1;
    if v_row."id" is not null then
      return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('description', x."description", 'quantity', x."quantity" * coalesce(x."periods", 1), 'unitAmount', x."unit_amount"::text,
        'discountBps', x."discount_bps", 'taxRateBps', x."tax_rate_bps", 'taxCode', x."tax_code",
        'discountAmount', x."discount_amount", 'taxCodeId', x."tax_code_id", 'unitCost', x."unit_cost", 'costSource', x."cost_source", 'locationId', x."location_id", 'binId', x."bin_id", 'billingParty', x."billing_party", 'billingPartyId', x."billing_party_id", 'billingAccountId', x."billing_account_id",
        'product', case when x."product_type" is null then null else jsonb_build_object('type', x."product_type", 'id', x."product_id") end
      ) || case when x."unit" is null then '{}'::jsonb else jsonb_build_object('unit', x."unit"::text) end order by x."position"), '[]'::jsonb) into v_lines
    from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues");
    select jsonb_agg(jsonb_build_object('sourceLineId', x."id", 'quantity', x."quantity") order by x."position") into v_taken
    from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0;
    if not exists (select 1 from "better_supabase"."invoices" d where d."origin_type" = 'quote' and d."origin_id"::text = v_quote."id"::text and (d."deposit_bps" is not null or d."deposit_amount" is not null) and d."status" not in ('draft', 'void') and d."archived_at" is null and not (d."total" > 0 and d."credited_total" >= d."total")) then
      v_header := jsonb_build_object('discountBps', v_quote."discount_bps", 'discountAmount', v_quote."discount_amount"::text);
    else
      select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', 'Discount', 'quantity', 1, 'unitAmount', (-x."discount")::text,
          'taxRateBps', x."tax_rate_bps", 'taxCode', x."tax_code") order by x."tax_rate_bps"), '[]'::jsonb)
        into v_lines
      from "better_supabase"."quote_tax_lines" x where x."parent_id" = v_quote."id" and x."discount" <> 0;
    end if;
    select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', replace(coalesce(nullif(trim(invoice_from_quote.deposit_description), ''), 'Deposit {identifier}'), '{identifier}', d."identifier"), 'quantity', 1, 'unitAmount', (-(case when d."prices_include_tax" = v_quote."prices_include_tax" then y.amount when d."prices_include_tax" then round(y.amount * 10000.0 / (10000 + y.rate))::bigint else round(y.amount * (10000 + y.rate) / 10000.0)::bigint end))::text,
        'taxRateBps', y.rate) order by d."identifier", y.rate), '[]'::jsonb)
      into v_lines
    from "better_supabase"."invoices" d
    cross join lateral (
      select dl."tax_rate_bps" as rate, sum(round(dl."quantity" * dl."unit_amount") - (round(round(dl."quantity" * dl."unit_amount") * dl."discount_bps" / 10000.0) + least(coalesce(dl."discount_amount", 0), greatest(round(dl."quantity" * dl."unit_amount") - round(round(dl."quantity" * dl."unit_amount") * dl."discount_bps" / 10000.0), 0))))::bigint as amount
      from "better_supabase"."invoice_lines" dl where dl."parent_id" = d."id" and true
      group by 1
    ) y
    where d."origin_type" = 'quote' and d."origin_id"::text = v_quote."id"::text and (d."deposit_bps" is not null or d."deposit_amount" is not null) and d."status" not in ('draft', 'void') and d."archived_at" is null and not (d."total" > 0 and d."credited_total" >= d."total") and y.amount <> 0;
  elsif invoice_from_quote.deposit_amount is not null then
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit of ' || v_quote."identifier",
      'quantity', 1,
      'unitAmount', (case when v_quote."prices_include_tax" or v_quote."total" = 0 then invoice_from_quote.deposit_amount
        else round(invoice_from_quote.deposit_amount::numeric * v_quote."subtotal" / v_quote."total")::bigint end)::text,
      'taxRateBps', case when v_quote."subtotal" = 0 then 0 else round(v_quote."tax_total" * 10000.0 / v_quote."subtotal")::integer end));
  else
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit ' || (invoice_from_quote.deposit_bps / 100.0)::text || '% of ' || v_quote."identifier",
      'quantity', 1,
      'unitAmount', round(case when v_quote."prices_include_tax" then v_quote."total" else v_quote."subtotal" end::numeric * invoice_from_quote.deposit_bps / 10000)::bigint::text,
      'taxRateBps', case when v_quote."subtotal" = 0 then 0 else round(v_quote."tax_total" * 10000.0 / v_quote."subtotal")::integer end));
  end if;
  v_row := null;
  return "better_supabase"."create_invoice"(v_quote."tenant_id", jsonb_build_object(
    'title', v_quote."title", 'currency', v_quote."currency", 'depositBps', invoice_from_quote.deposit_bps, 'depositAmount', invoice_from_quote.deposit_amount::text, 'pricesIncludeTax', v_quote."prices_include_tax",
    'company', case when v_quote."company_id" is null then null else jsonb_build_object('type', v_quote."company_type", 'id', v_quote."company_id") end,
    'contact', case when v_quote."contact_id" is null then null else jsonb_build_object('type', v_quote."contact_type", 'id', v_quote."contact_id") end,
    'origin', jsonb_build_object('type', 'quote', 'id', v_quote."id"::text) || case when v_taken is null then '{}'::jsonb else jsonb_build_object('lines', v_taken) end) || v_header, v_lines);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_sources (
  tenant      uuid,
  party       jsonb,
  source_refs jsonb,
  options     jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_refs jsonb := invoice_from_sources.source_refs;
  v_options jsonb := coalesce(invoice_from_sources.options, '{}'::jsonb);
  v_cand jsonb := '[]'::jsonb;
  v_time jsonb;
  v_time_seen integer := 0;
  v_time_ids jsonb;
  v_claimed jsonb;
  v_ref jsonb;
  v_group record;
  v_group_rows jsonb;
  v_lines jsonb;
  v_attrs jsonb;
  v_company jsonb;
  v_invoice jsonb;
  v_invoices jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
  v_link record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if better_supabase.import_run() is not null then
    raise exception 'sources are not invoiced in import mode; import the invoices instead' using errcode = '55000', hint = 'INVOICE_SOURCES_IMPORTING';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', invoice_from_sources.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if jsonb_typeof(invoice_from_sources.party) is distinct from 'object' or nullif(trim(invoice_from_sources.party ->> 'type'), '') is null
    or nullif(trim(invoice_from_sources.party ->> 'id'), '') is null then
    raise exception 'party is { type, id }' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_refs) is distinct from 'array' or jsonb_array_length(v_refs) not between 1 and 200 then
    raise exception 'source_refs is a list of 1 to 200 sources' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_options) is distinct from 'object' then
    raise exception 'options is an object' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e loop
    if jsonb_typeof(v_ref) is distinct from 'object' or (v_ref ->> 'type') is null or (v_ref ->> 'type') not in ('order', 'shipment', 'time') then
      raise exception 'each source is an object with a type of order, shipment or time' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
    if (v_ref ->> 'type') = 'time' then
      null;
    elsif (v_ref ->> 'id') is null or (v_ref ->> 'id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'an order or shipment source needs an id' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    elsif (v_ref ->> 'type') = 'shipment' and false then
      raise exception 'this layout has no shipments with a subject to invoice' using errcode = '22023', hint = 'INVOICE_SOURCE_UNSUPPORTED';
    elsif v_ref -> 'lines' is not null and (jsonb_typeof(v_ref -> 'lines') is distinct from 'array' or (v_ref ->> 'type') <> 'order'
      or exists (select 1 from jsonb_array_elements(v_ref -> 'lines') w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
        or (w ->> 'quantity') is null or (w ->> 'quantity') !~ '^[0-9]{1,10}$' or (w ->> 'quantity')::numeric <= 0)) then
      raise exception 'lines is a list of { id, quantity } with a whole positive quantity, on an order source' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
  end loop;
  perform pg_advisory_xact_lock(hashtextextended('invoice_sources:' || invoice_from_sources.tenant::text, 0));
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') loop
    if (v_ref ->> 'type') = 'order' then
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such order in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected") then
        raise exception 'an order is invoiced once it is confirmed or paid and wasn''t invoiced at checkout' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
    else
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid and sh."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such shipment in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid
        and sh."status" = 'delivered' and sh."subject_type" = 'order') then
        raise exception 'a shipment is invoiced once it is delivered and belongs to an order' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
      null;
    end if;
  end loop;
  select coalesce(jsonb_agg(to_jsonb(c) order by c."sourceType", c.ref, c."sourceId", c.pos), '[]'::jsonb) into v_cand
  from (
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    r.ref, r.pos, r.title || ' (' || r.ref || ')' as description, q.qty, r.avail, r.requested,
    r.unit_amount as "unitAmount",
    (round(r.discount::numeric * (r.done + q.qty) / r.order_quantity) - round(r.discount::numeric * r.done / r.order_quantity))::bigint as "discountAmount",
    case when n.net > 0 then round(r.tax * 10000.0 / n.net)::integer else 0 end as "taxRateBps",
    r.tax_code_id as "taxCodeId", r.variant, r.billing_party as "billingParty", r.billing_party_id as "billingPartyId",
    r.billing_account_id as "billingAccountId", r.unit_cost as "unitCost", r.currency, r.tax_inclusive as "taxInclusive", r.buyer
  from (
    select 'order'::text as source_type, o."id" as source_id, l."id" as source_line, l."id" as order_line,
      o."number"::text as ref, l."position" as pos, l."title" as title,
      greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end - l."quantity_returned", 0)::numeric - d.done as avail,
      want.qty as requested, d.done, l."quantity"::numeric as order_quantity, l."unit_amount" as unit_amount,
      l."discount" as discount, l."total" as total, l."tax" as tax, o."tax_inclusive" as tax_inclusive,
      l."tax_code_id" as tax_code_id, l."variant_id" as variant,
      l."billing_party" as billing_party,
      l."billing_party_id" as billing_party_id,
      l."billing_account_id" as billing_account_id,
      l."unit_cost" as unit_cost,
      o."currency"::text as currency, o."buyer" as buyer
    from jsonb_array_elements(v_refs) r0(ref)
    join "better_supabase"."orders" o on r0.ref ->> 'type' = 'order' and o."id" = (r0.ref ->> 'id')::uuid and o."tenant_id" = invoice_from_sources.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
    join "better_supabase"."order_lines" l on l."order_id" = o."id"
    left join lateral (select (w ->> 'quantity')::numeric as qty from jsonb_array_elements(r0.ref -> 'lines') w
      where (w ->> 'id')::uuid = l."id" limit 1) want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d
    where r0.ref -> 'lines' is null or want.qty is not null
    union all
    select 'shipment'::text, sh."id", sl."id", l."id",
      coalesce(sh."reference", sh."id"::text), l."position", l."title",
      least(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0),
        greatest(l."quantity" - l."quantity_returned", 0)::numeric - d.done),
      null::numeric, d.done, l."quantity"::numeric, l."unit_amount",
      l."discount", l."total", l."tax", o."tax_inclusive",
      l."tax_code_id", l."variant_id",
      l."billing_party",
      l."billing_party_id",
      l."billing_account_id",
      l."unit_cost",
      o."currency"::text, o."buyer"
    from jsonb_array_elements(v_refs) r0(ref)
    join "better_supabase"."shipments" sh on r0.ref ->> 'type' = 'shipment' and sh."id" = (r0.ref ->> 'id')::uuid and sh."tenant_id" = invoice_from_sources.tenant
      and sh."status" = 'delivered' and sh."subject_type" = 'order'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    join "better_supabase"."orders" o on o."id"::text = sh."subject_id" and o."tenant_id" = sh."tenant_id" and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
    join lateral (select x.* from "better_supabase"."order_lines" x where x."order_id" = o."id" and x."variant_id" = sl."variant_id"
      order by x."position", x."id" limit 1) l on true
    left join lateral (select null::numeric as qty) want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d) r
  cross join lateral (select case when r.requested is null then r.avail else least(r.requested, r.avail) end as qty) q
  cross join lateral (select case when r.tax_inclusive then r.total - r.tax else r.total end as net) n
  where q.qty > 0 or r.avail <= 0 or r.requested is not null) c;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' = 'time' loop
    v_time := "better_supabase"."time_lines_for_invoice"(invoice_from_sources.tenant, coalesce(v_ref -> 'scope', '{}'::jsonb), coalesce(coalesce(v_ref -> 'scope', '{}'::jsonb) ->> 'groupBy', 'subject'));
    v_cand := v_cand || coalesce((select jsonb_agg(jsonb_build_object(
        'sourceType', 'time', 'sourceId', null, 'description', x.value ->> 'description', 'qty', (x.value ->> 'quantity')::numeric,
        'avail', (x.value ->> 'quantity')::numeric, 'unitAmount', (x.value ->> 'unitAmount')::bigint, 'discountAmount', 0, 'taxRateBps', 0,
        'billingParty', 'customer', 'currency', x.value ->> 'currency', 'taxInclusive', false, 'entryIds', x.value -> 'entryIds')
        order by x.ordinality) from jsonb_array_elements(v_time) with ordinality x(value, ordinality)), '[]'::jsonb);
    v_time_seen := v_time_seen + 1;
  end loop;
  if exists (select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'requested' is not null
    and (e.value ->> 'requested')::numeric > (e.value ->> 'avail')::numeric and (e.value ->> 'avail')::numeric > 0) then
    raise exception 'a line is invoiced for more than is delivered and not yet invoiced' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where jsonb_typeof(e.value -> 'buyer') = 'object' and e.value -> 'buyer' ->> 'id' is not null
    and (e.value -> 'buyer' ->> 'id') is distinct from (invoice_from_sources.party ->> 'id')
    and (e.value ->> 'qty')::numeric > 0) then
    raise exception 'an order was placed by another buyer than the party' using errcode = '22023', hint = 'INVOICE_SOURCE_PARTY';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('type', r.value ->> 'type', 'id', r.value ->> 'id', 'reason', 'invoiced')), '[]'::jsonb) into v_skipped
  from jsonb_array_elements(v_refs) r
  where r.value ->> 'type' in ('order', 'shipment') and not exists (
    select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'sourceId' = r.value ->> 'id' and (e.value ->> 'qty')::numeric > 0);
  for v_group in
    select distinct e.value ->> 'billingParty' as billing_party, e.value ->> 'billingPartyId' as billing_party_id,
      e.value ->> 'currency' as currency, (e.value ->> 'taxInclusive')::boolean as tax_inclusive
    from jsonb_array_elements(v_cand) e where (e.value ->> 'qty')::numeric > 0
    order by 1, 2 nulls first, 3, 4
  loop
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'description', e.value ->> 'description', 'quantity', (e.value ->> 'qty')::numeric,
        'unitAmount', (e.value ->> 'unitAmount'), 'discountAmount', (e.value ->> 'discountAmount'),
        'taxRateBps', (e.value ->> 'taxRateBps')::integer, 'taxCodeId', e.value ->> 'taxCodeId',
        'billingParty', e.value ->> 'billingParty', 'billingPartyId', e.value ->> 'billingPartyId',
        'billingAccountId', e.value ->> 'billingAccountId', 'unitCost', e.value ->> 'unitCost',
        'product', case when e.value ->> 'variant' is null then null else jsonb_build_object('type', 'product_variant', 'id', e.value ->> 'variant') end)) order by e.ordinality), jsonb_agg(e.value order by e.ordinality),
      coalesce(jsonb_agg(e.value -> 'entryIds') filter (where e.value ->> 'sourceType' = 'time'), '[]'::jsonb)
      into v_lines, v_group_rows, v_time_ids
    from jsonb_array_elements(v_cand) with ordinality e(value, ordinality)
    where (e.value ->> 'qty')::numeric > 0 and e.value ->> 'billingParty' = v_group.billing_party
      and e.value ->> 'billingPartyId' is not distinct from v_group.billing_party_id
      and e.value ->> 'currency' = v_group.currency and (e.value ->> 'taxInclusive')::boolean = v_group.tax_inclusive;
    select coalesce(jsonb_agg(z.id), '[]'::jsonb) into v_time_ids from (
      select distinct x.value as id from jsonb_array_elements(v_time_ids) g, jsonb_array_elements(g.value) x(value)) z;
    v_company := case when v_group.billing_party <> 'customer' and v_group.billing_party_id is not null
      then jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', v_group.billing_party_id)
      else jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', invoice_from_sources.party ->> 'id') end;
    v_attrs := (coalesce(v_options -> 'attrs', '{}'::jsonb) - 'origin' - 'currency' - 'company' - 'pricesIncludeTax')
      || jsonb_build_object('company', v_company, 'currency', v_group.currency,
        'title', coalesce(nullif(trim(v_options ->> 'title'), ''), nullif(trim(v_options -> 'attrs' ->> 'title'), ''), 'Delivered goods and services'))
      || case when v_group.tax_inclusive then jsonb_build_object('pricesIncludeTax', true) else '{}'::jsonb end;
    v_invoice := "better_supabase"."create_invoice"(invoice_from_sources.tenant, v_attrs, v_lines);
    insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "source_line_id", "order_line_id", "quantity")
    select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, g.value ->> 'sourceType', (g.value ->> 'sourceId')::uuid, (g.value ->> 'sourceLine')::uuid, (g.value ->> 'orderLine')::uuid, (g.value ->> 'qty')::numeric
    from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
    where g.value ->> 'sourceType' <> 'time';
    for v_link in
      select y."order_id"::text as id, jsonb_agg(jsonb_build_object('sourceLineId', z.line, 'quantity', z.quantity) order by y."position") as lines
      from (
        select (g.value ->> 'orderLine')::uuid as line, sum((g.value ->> 'qty')::numeric) as quantity
        from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' <> 'time' group by 1
      ) z join "better_supabase"."order_lines" y on y."id" = z.line
      group by 1 order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'order', v_link.id, 'invoice', (v_invoice ->> 'id'), v_link.lines, 'copy', null);
    end loop;
    for v_link in
      select distinct g.value ->> 'sourceId' as id from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' = 'shipment' order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'shipment', v_link.id, 'invoice', (v_invoice ->> 'id'), null, 'lineage', null);
    end loop;
    if jsonb_array_length(v_time_ids) > 0 then
      v_claimed := "better_supabase"."claim_time_for_invoice"(invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, v_time_ids);
      insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "quantity")
      select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, 'time', (x.value)::uuid,
        greatest(round(((c.value ->> 'seconds')::numeric) / 3600.0, 4), 0.0001)
      from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
      cross join lateral jsonb_array_elements_text(coalesce(g.value -> 'entryIds', '[]'::jsonb)) x(value)
      join jsonb_array_elements(v_claimed) c(value) on c.value ->> 'entryId' = x.value
      where g.value ->> 'sourceType' = 'time';
    end if;
    v_invoices := v_invoices || jsonb_build_array(v_invoice);
  end loop;
  return jsonb_build_object('invoices', v_invoices, 'skipped', v_skipped);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_time (
  tenant   uuid,
  attrs    jsonb,
  scope    jsonb DEFAULT NULL::jsonb,
  group_by text  DEFAULT 'subject'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
  v_entry text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (select coalesce(bool_and(h."status" = 'approved'), not coalesce((v_scope ->> 'requireApproval')::boolean, false))
        from "better_supabase"."hours_approval_entries" k join "better_supabase"."hours_approvals" h on h."id" = k."approval_id" where k."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (select coalesce(bool_and(h."status" = 'approved'), not coalesce((v_scope ->> 'requireApproval')::boolean, false))
        from "better_supabase"."hours_approval_entries" k join "better_supabase"."hours_approvals" h on h."id" = k."approval_id" where k."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (select coalesce(bool_and(h."status" = 'approved'), not coalesce((v_scope ->> 'requireApproval')::boolean, false))
        from "better_supabase"."hours_approval_entries" k join "better_supabase"."hours_approvals" h on h."id" = k."approval_id" where k."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  for v_entry in select jsonb_array_elements_text(v_entries) loop
    perform "better_supabase"."record_document_flow"(invoice_from_time.tenant, 'time_entry', v_entry, 'invoice', v_invoice ->> 'id', null, 'lineage', null);
  end loop;
  perform "better_supabase".emit_event('time_entry.invoiced', jsonb_build_object('organizationId', invoice_from_time.tenant, 'invoiceId', v_invoice ->> 'id', 'entryIds', v_entries, 'currency', v_currency, 'total', v_total::text), 'invoices/' || (v_invoice ->> 'id'), (invoice_from_time.tenant::text)::text, null, 'better-supabase/billable-time');
  perform better_supabase.audit_event(
    event_type => 'time_entry.invoiced',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_invoice ->> 'id',
    summary => 'invoiced time',
    tenant => (invoice_from_time.tenant::text)::uuid,
    metadata => jsonb_build_object('organizationId', invoice_from_time.tenant, 'invoiceId', v_invoice ->> 'id', 'entryIds', v_entries, 'currency', v_currency, 'total', v_total::text)
  );
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_work_order (
  work_order_id uuid,
  attrs         jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_posting record;
  v_attrs jsonb := coalesce(invoice_from_work_order.attrs, '{}'::jsonb);
  v_amounts jsonb := coalesce(invoice_from_work_order.attrs -> 'partAmounts', '{}'::jsonb);
  v_entries jsonb;
  v_unbilled jsonb;
  v_time jsonb;
  v_parts jsonb;
  v_currency text;
  v_invoice jsonb;
  v_id text;
begin
  select * into v_order from "better_supabase"."work_orders" x where x."id" = invoice_from_work_order.work_order_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'dispatch.read'), false)) or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'billable_time.invoice'), false)) then
    raise exception 'no such work order you can bill' using errcode = 'P0002', hint = 'BILLABLE_TIME_WORK_ORDER_NOT_FOUND';
  end if;
  select * into v_posting from "better_supabase"."work_order_postings" x where x."work_order_id" = v_order."id";
  if v_posting."id" is null then
    raise exception 'post the work order before it is billed' using errcode = '55000', hint = 'BILLABLE_TIME_WORK_ORDER_NOT_POSTED';
  end if;
  select y."target_id" into v_id from "better_supabase"."document_links" y where y."tenant_id" = v_order."tenant_id" and y."source_type" = 'work_order' and y."source_id" = v_order."id"::text
      and y."target_type" = 'invoice' and y."released_at" is null limit 1;
  if v_id is not null then
    return "better_supabase"."get_invoice"(v_id::uuid);
  end if;
  if jsonb_typeof(v_amounts) <> 'object' or exists (select 1 from jsonb_each_text(v_amounts) g where g.value !~ '^[0-9]{1,15}$') then
    raise exception 'partAmounts maps a part id to its unit amount in minor units' using errcode = '22023', hint = 'BILLABLE_TIME_PART_AMOUNT';
  end if;
  if exists (select 1 from jsonb_array_elements(v_posting."lines") g where g ->> 'type' = 'part' and v_amounts ->> (g ->> 'partId') is null) then
    raise exception 'a part has no unit amount; pass it in attrs.partAmounts' using errcode = '22023', hint = 'BILLABLE_TIME_PART_AMOUNT';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || v_order."tenant_id"::text, 0));
  v_entries := "better_supabase"."time_from_work_order"(v_order."id") -> 'entryIds';
  select coalesce(jsonb_agg(g.id), '[]'::jsonb) into v_unbilled
  from jsonb_array_elements_text(v_entries) g(id)
  where not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id"::text = g.id);
  v_time := case when jsonb_array_length(v_unbilled) = 0 then '[]'::jsonb
    else "better_supabase"."time_lines_for_invoice"(v_order."tenant_id", jsonb_build_object('entryIds', v_unbilled), 'member') end;
  if (select count(*) from jsonb_array_elements(v_time) g, jsonb_array_elements(g -> 'entryIds') x) <> jsonb_array_length(v_unbilled) then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if (select count(distinct g ->> 'currency') from jsonb_array_elements(v_time) g) > 1 then
    raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
  end if;
  v_currency := coalesce(v_time -> 0 ->> 'currency', upper(v_attrs ->> 'currency'));
  if upper(v_attrs ->> 'currency') is distinct from v_currency and v_attrs ->> 'currency' is not null then
    raise exception 'the time is rated in another currency than attrs.currency' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', g ->> 'name', 'quantity', (g ->> 'quantity')::numeric, 'unitAmount', v_amounts ->> (g ->> 'partId')) order by n), '[]'::jsonb) into v_parts
  from jsonb_array_elements(v_posting."lines") with ordinality as x(g, n) where g ->> 'type' = 'part';
  if jsonb_array_length(v_time) + jsonb_array_length(v_parts) = 0 then
    raise exception 'this work order has no billable time or parts' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(v_order."tenant_id",
    jsonb_build_object('title', v_order."title") || case when v_order."subject_type" = 'company' then jsonb_build_object('company', jsonb_build_object('type', v_order."subject_type", 'id', v_order."subject_id")) else '{}'::jsonb end || (v_attrs - 'partAmounts' - 'origin') || jsonb_build_object('currency', v_currency),
    coalesce((select jsonb_agg(jsonb_build_object('description', g ->> 'description', 'quantity', (g ->> 'quantity')::numeric, 'unitAmount', g ->> 'unitAmount')) from jsonb_array_elements(v_time) g), '[]'::jsonb) || v_parts);
  if jsonb_array_length(v_unbilled) > 0 then
    perform "better_supabase"."claim_time_for_invoice"(v_order."tenant_id", (v_invoice ->> 'id')::uuid, v_unbilled);
  end if;
  perform "better_supabase"."record_document_flow"(v_order."tenant_id", 'work_order', v_order."id"::text, 'invoice', v_invoice ->> 'id', null, 'copy', null);
  return v_invoice;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.link_documents (
  tenant      uuid,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  lines       jsonb DEFAULT NULL::jsonb,
  kind        text  DEFAULT 'copy'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.link_header_tenant (
  doc_type text,
  doc_id   text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
begin
  if link_header_tenant.doc_type = 'purchase_order' then
    select x."tenant_id" into v_tenant from "better_supabase"."purchase_orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."purchase_orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'purchase_requisition' then
    select x."tenant_id" into v_tenant from "better_supabase"."purchase_requisitions" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."purchase_requisitions")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'order' then
    select x."tenant_id" into v_tenant from "better_supabase"."orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'time_entry' then
    select x."tenant_id" into v_tenant from "better_supabase"."time_entries" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."time_entries")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'deal' then
    select x."tenant_id" into v_tenant from "better_supabase"."deals" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."deals")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'work_item' then
    select x."tenant_id" into v_tenant from "better_supabase"."work_items" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."work_items")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'quote' then
    select x."tenant_id" into v_tenant from "better_supabase"."quotes" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."quotes")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'invoice' then
    select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."invoices")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'application' then
    select x."tenant_id" into v_tenant from "better_supabase"."applications" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."applications")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'employee' then
    select x."tenant_id" into v_tenant from "better_supabase"."employees" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."employees")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'work_order' then
    select x."tenant_id" into v_tenant from "better_supabase"."work_orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."work_orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'shipment' then
    select x."tenant_id" into v_tenant from "better_supabase"."shipments" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."shipments")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'contract' then
    select x."tenant_id" into v_tenant from "better_supabase"."contracts" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."contracts")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'case' then
    select x."tenant_id" into v_tenant from "better_supabase"."cases" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."cases")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'pick_list' then
    select x."tenant_id" into v_tenant from "better_supabase"."pick_lists" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."pick_lists")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'rfq' then
    select x."tenant_id" into v_tenant from "better_supabase"."rfqs" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."rfqs")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'payment' then
    select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."payments")."id");
    return v_tenant;
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.link_line_quantity (
  doc_type text,
  doc_id   text,
  line_id  text
)
  RETURNS numeric
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quantity numeric;
begin
  if link_line_quantity.doc_type = 'purchase_order' then
    select x."quantity_ordered"::numeric into v_quantity from "better_supabase"."purchase_order_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."purchase_order_lines")."id") and x."purchase_order_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'order' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."order_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."order_lines")."id") and x."order_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'quote' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."quote_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."quote_lines")."id") and x."parent_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'invoice' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."invoice_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."invoice_lines")."id") and x."parent_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_document_links (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (not (v_filters -> 'sourceType' is not null and jsonb_typeof(v_filters -> 'sourceType') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceType') = 'array' and jsonb_array_length(v_filters -> 'sourceType') = 0)) or (x."source_type")::text = any((case when jsonb_typeof(v_filters -> 'sourceType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceType')) else array[v_filters ->> 'sourceType'] end)::text[]))
        and (not (v_filters -> 'sourceId' is not null and jsonb_typeof(v_filters -> 'sourceId') <> 'null' and not (jsonb_typeof(v_filters -> 'sourceId') = 'array' and jsonb_array_length(v_filters -> 'sourceId') = 0)) or (x."source_id")::text = any((case when jsonb_typeof(v_filters -> 'sourceId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'sourceId')) else array[v_filters ->> 'sourceId'] end)::text[]))
        and (not (v_filters -> 'targetType' is not null and jsonb_typeof(v_filters -> 'targetType') <> 'null' and not (jsonb_typeof(v_filters -> 'targetType') = 'array' and jsonb_array_length(v_filters -> 'targetType') = 0)) or (x."target_type")::text = any((case when jsonb_typeof(v_filters -> 'targetType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetType')) else array[v_filters ->> 'targetType'] end)::text[]))
        and (not (v_filters -> 'targetId' is not null and jsonb_typeof(v_filters -> 'targetId') <> 'null' and not (jsonb_typeof(v_filters -> 'targetId') = 'array' and jsonb_array_length(v_filters -> 'targetId') = 0)) or (x."target_id")::text = any((case when jsonb_typeof(v_filters -> 'targetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'targetId')) else array[v_filters ->> 'targetId'] end)::text[]))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.open_case_as (
  kind_id  uuid,
  input    jsonb,
  reporter uuid  DEFAULT NULL::uuid
)
  RETURNS better_supabase.cases
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_kind "better_supabase"."case_kinds";
  v_row "better_supabase"."cases";
  v_input jsonb := coalesce(open_case_as.input, '{}'::jsonb);
  v_title text := trim(v_input ->> 'title');
  v_seq bigint;
  v_identifier text;
  v_last text;
  v_rank text;
begin
  select * into v_kind from "better_supabase"."case_kinds" x where x."id" = open_case_as.kind_id;
  if not found then
    raise exception 'no such case kind in this organization' using errcode = 'P0002', hint = 'CASE_KIND_NOT_FOUND';
  end if;
  if v_kind."archived_at" is not null then
    raise exception 'the case kind is archived' using errcode = '55000', hint = 'CASE_KIND_ARCHIVED';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a case needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  if length(v_input ->> 'description') > 20000 then
    raise exception 'description is at most 20000 characters' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  if v_input ? 'reporterContact' and jsonb_typeof(v_input -> 'reporterContact') not in ('object', 'null') then
    raise exception 'reporterContact must be an object' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  if v_input ? 'severity' and v_input ->> 'severity' is not null and not ((v_input ->> 'severity') = any (array['low', 'medium', 'high', 'critical']::text[])) then
    raise exception 'the severity is not one of options.severities' using errcode = '22023', hint = 'CASE_SEVERITY_UNKNOWN';
  end if;
  if v_input ? 'source' and not (coalesce(v_input ->> 'source', '') = any (array['internal', 'customer', 'supplier', 'inspection', 'regulator', 'employee', 'anonymous']::text[])) then
    raise exception 'the source is not one of options.sources' using errcode = '22023', hint = 'CASE_SOURCE_UNKNOWN';
  end if;
  if v_input ? 'fields' and jsonb_typeof(v_input -> 'fields') not in ('object', 'null') then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'CASE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_case_open"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_kind."tenant_id", v_input || jsonb_build_object('kind', v_kind."key");
    end if;
  end;
  if v_kind."pipeline_id" is null then
    perform "better_supabase"."ensure_case_kinds"(v_kind."tenant_id");
    select * into v_kind from "better_supabase"."case_kinds" x where x."id" = open_case_as.kind_id;
  end if;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'case' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_identifier := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'case' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    v_seq := "better_supabase"."register_fixed_number"(v_kind."tenant_id", 'case', v_identifier, now(), '');
    perform set_config('better_supabase.fixed_number', '', true);
  else
    v_seq := "better_supabase"."next_number"(v_kind."tenant_id", 'case', now(), '');
  v_identifier := better_supabase.format_assigned_number('{yyyy}-{n:4}', v_seq, now());
  end if;
  select max(x."rank") into v_last from "better_supabase"."cases" x
  where x."tenant_id" = v_kind."tenant_id" and x."pipeline_id" = v_kind."pipeline_id";
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  insert into "better_supabase"."cases" ("tenant_id", "kind_id", "number", "sequence", "title", "severity", "source", "reporter_id", "owner_id", "occurred_at", "due_on", "pipeline_id", "rank", "description", "reporter_contact", "created_by")
  values (v_kind."tenant_id", v_kind."id", v_kind."prefix" || '-' || v_identifier, v_seq, v_title,
    v_input ->> 'severity', coalesce(v_input ->> 'source', 'internal'), open_case_as.reporter,
    nullif(v_input ->> 'ownerId', '')::uuid, nullif(v_input ->> 'occurredAt', '')::timestamptz, nullif(v_input ->> 'dueOn', '')::date,
    v_kind."pipeline_id", v_rank, nullif(trim(v_input ->> 'description'), ''), nullif(v_input -> 'reporterContact', 'null'::jsonb), auth.uid())
  returning * into v_row;
  if v_input ->> 'originType' is not null and v_input ->> 'originId' is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_input ->> 'originType', v_input ->> 'originId', 'case', v_row."id"::text, null, 'lineage', null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'case', v_row."id"::text, v_input ->> 'originType', v_input ->> 'originId', auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'case' and x."source_id" = v_row."id"::text
    );
  end if;
  perform "better_supabase".emit_event('case.created', jsonb_build_object('organizationId', v_row."tenant_id", 'caseId', v_row."id", 'kind', v_kind."key", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status"), 'cases/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/cases');
  perform better_supabase.audit_event(
    event_type => 'case.created',
    category => 'data',
    target_type => 'case',
    record_id => v_row."id"::text,
    target_label => v_row."number" || ' ' || v_row."title",
    summary => 'case opened',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'caseId', v_row."id", 'kind', v_kind."key", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_case_open"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return v_row;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.open_payment (
  tenant          uuid,
  subject_type    text,
  subject_id      text,
  amount          bigint,
  currency        text,
  idempotency_key text,
  provider        text,
  account_id      uuid   DEFAULT NULL::uuid,
  capture_method  text   DEFAULT 'automatic'::text,
  customer        text   DEFAULT NULL::text,
  description     text   DEFAULT NULL::text,
  metadata        jsonb  DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not (case open_payment.subject_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (open_payment.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (open_payment.subject_id)::uuid and s."id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (open_payment.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (open_payment.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (open_payment.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (open_payment.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(open_payment.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(open_payment.subject_type, open_payment.subject_id, 'read')) then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_row."subject_type", v_row."subject_id", 'payment', v_row."id"::text, null, 'lineage', null);
  perform "better_supabase".emit_event('payment.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"), 'payments/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/payments');
  perform better_supabase.audit_event(
    event_type => 'payment.created',
    category => 'billing',
    target_type => 'payment',
    record_id => v_row."id"::text,
    summary => 'opened a payment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.order_from_document (
  p_tenant   uuid,
  p_attrs    jsonb,
  p_lines    jsonb,
  p_location uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_line record;
  v_allocation jsonb;
  v_seq bigint;
  v_number text;
  v_id uuid;
  v_claims text;
  v_warnings jsonb;
begin
  if p_attrs -> 'origin' is not null then
    select x."id" into v_id from "better_supabase"."orders" x
    where x."tenant_id" = p_tenant and x."origin_type" in (p_attrs #>> '{origin,type}', coalesce(p_attrs #>> '{origin,was}', p_attrs #>> '{origin,type}')) and x."origin_id" = p_attrs #>> '{origin,id}'
      and x."status" <> 'cancelled'
    limit 1;
    if v_id is not null then
      return "better_supabase"."order_json"(v_id) || jsonb_build_object('created', false);
    end if;
  end if;
  if nullif(p_attrs ->> 'externalId', '') is not null then
    select x."id" into v_id from "better_supabase"."orders" x
    where x."tenant_id" = p_tenant and x."source" = p_attrs ->> 'source' and x."external_id" = p_attrs ->> 'externalId';
    if v_id is not null then
      return "better_supabase"."order_json"(v_id) || jsonb_build_object('created', false);
    end if;
  end if;
  if not coalesce((p_attrs ->> 'draft')::boolean, false) then
    declare
      v_limit bigint;
      v_block text;
    begin
      select s.credit_limit, s.credit_block into v_limit, v_block from (select p."credit_limit", p."credit_currency", p."credit_block" from "better_supabase"."companies" p where p."id" = better_supabase.try_column_type(coalesce(nullif(p_attrs #>> '{party,id}', ''), (select p."id"::text from "better_supabase"."people" p where p."user_id" = nullif(p_attrs ->> 'customerId', '')::uuid and p."tenant_id" = p_tenant and p."merged_into" is null order by p."created_at" limit 1)), (null::"better_supabase"."companies")."id") and p."tenant_id" = p_tenant and p."merged_into" is null union all select p."credit_limit", p."credit_currency", p."credit_block" from "better_supabase"."people" p where p."id" = better_supabase.try_column_type(coalesce(nullif(p_attrs #>> '{party,id}', ''), (select p."id"::text from "better_supabase"."people" p where p."user_id" = nullif(p_attrs ->> 'customerId', '')::uuid and p."tenant_id" = p_tenant and p."merged_into" is null order by p."created_at" limit 1)), (null::"better_supabase"."people")."id") and p."tenant_id" = p_tenant and p."merged_into" is null) s(credit_limit, credit_currency, credit_block)
      where s.credit_limit is not null and coalesce(s.credit_currency, (p_attrs ->> 'currency')) = (p_attrs ->> 'currency')
      order by s.credit_limit limit 1;
      if v_limit is not null and v_block is distinct from 'none' and (select coalesce(sum(greatest(x."total" - x."paid_total", 0)), 0) from "better_supabase"."orders" x
        where (x."customer_id" = nullif(p_attrs ->> 'customerId', '')::uuid or x."party_id" = coalesce(nullif(p_attrs #>> '{party,id}', ''), (select p."id"::text from "better_supabase"."people" p where p."user_id" = nullif(p_attrs ->> 'customerId', '')::uuid and p."tenant_id" = p_tenant and p."merged_into" is null order by p."created_at" limit 1))) and x."tenant_id" = p_tenant and x."currency" = (p_attrs ->> 'currency')
          and x."status" not in ('cancelled', 'refunded')) + (p_attrs ->> 'total')::bigint > v_limit and not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', p_tenant, 'orders.override_credit'), false)) then
        if v_block = 'soft' then
          v_warnings := coalesce(v_warnings, '[]'::jsonb) || jsonb_build_array(jsonb_build_object(
            'code', 'ORDER_CREDIT_LIMIT_EXCEEDED', 'message', 'the order takes the customer over their credit limit', 'limit', v_limit::text));
        else
          raise exception 'the order takes the customer over their credit limit' using errcode = '55000', hint = 'ORDER_CREDIT_LIMIT_EXCEEDED';
        end if;
      end if;
    end;
  end if;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'order' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'order' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    perform set_config('better_supabase.fixed_number', '', true);
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_tenant::text || ':commerce:order', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."orders" x where x."tenant_id" = p_tenant;
  v_number := v_seq::text;
  end if;
  insert into "better_supabase"."orders" ("tenant_id", "number", "sequence", "customer_id", "email", "status", "currency",
    "subtotal", "discount_total", "shipping_total", "tax_total", "total", "tax_inclusive",
    "shipping_address", "billing_address", "origin_type", "origin_id", "channel", "source", "external_id", "invoicing_policy", "delivery_method", "quote_id", "order_discount", "promotion_id", "payment_required", "deposit_amount", "party_type", "party_id")
  values (p_tenant, v_number, v_seq, nullif(p_attrs ->> 'customerId', '')::uuid, lower(nullif(trim(p_attrs ->> 'email'), '')), case when coalesce((p_attrs ->> 'draft')::boolean, false) then 'draft' else 'confirmed' end, p_attrs ->> 'currency',
    (p_attrs ->> 'subtotal')::bigint, (p_attrs ->> 'discountTotal')::bigint, (p_attrs ->> 'shippingTotal')::bigint,
    (p_attrs ->> 'taxTotal')::bigint, (p_attrs ->> 'total')::bigint, coalesce((p_attrs ->> 'taxInclusive')::boolean, false),
    p_attrs -> 'shippingAddress', p_attrs -> 'billingAddress', p_attrs #>> '{origin,type}', p_attrs #>> '{origin,id}', nullif(p_attrs ->> 'channel', ''), nullif(p_attrs ->> 'source', ''), nullif(p_attrs ->> 'externalId', ''), coalesce(nullif(p_attrs ->> 'invoicingPolicy', ''), 'on_order'), nullif(p_attrs ->> 'deliveryMethod', ''), nullif(p_attrs ->> 'quoteId', '')::uuid, coalesce((p_attrs ->> 'orderDiscount')::bigint, 0), nullif(p_attrs ->> 'promotionId', '')::uuid, coalesce((p_attrs ->> 'paymentRequired')::boolean, false), nullif(p_attrs ->> 'deposit', '')::bigint, nullif(p_attrs #>> '{party,type}', ''), nullif(p_attrs #>> '{party,id}', ''))
  returning "id" into v_id;
  insert into "better_supabase"."order_lines" ("tenant_id", "order_id", "position", "variant_id", "product_id", "sku", "title",
    "quantity", "unit_amount", "subtotal", "discount", "tax", "total", "requires_shipping", "unit", "description", "line_type")
  select p_tenant, v_id, e.n, nullif(e.l ->> 'variantId', '')::uuid, nullif(e.l ->> 'productId', '')::uuid, e.l ->> 'sku', e.l ->> 'title',
    (e.l ->> 'quantity')::numeric, (e.l ->> 'unitAmount')::bigint, (e.l ->> 'subtotal')::bigint, (e.l ->> 'discount')::bigint,
    (e.l ->> 'tax')::bigint, (e.l ->> 'total')::bigint, (e.l ->> 'requiresShipping')::boolean, nullif(e.l ->> 'unit', ''), nullif(e.l ->> 'description', ''), coalesce(nullif(e.l ->> 'lineType', ''), 'item')
  from jsonb_array_elements(p_lines) with ordinality as e(l, n);
  if p_attrs -> 'origin' is not null then
    perform "better_supabase"."record_document_flow"(p_tenant, p_attrs #>> '{origin,type}', p_attrs #>> '{origin,id}', 'order', v_id::text, (select jsonb_agg(g.value || jsonb_build_object('targetLineId', y."id"))
        from jsonb_array_elements(coalesce(p_attrs #> '{origin,lines}', '[]'::jsonb)) g(value)
        join "better_supabase"."order_lines" y on y."order_id" = v_id and y."position" = (g.value ->> 'position')::integer), case when (select jsonb_agg(g.value || jsonb_build_object('targetLineId', y."id"))
        from jsonb_array_elements(coalesce(p_attrs #> '{origin,lines}', '[]'::jsonb)) g(value)
        join "better_supabase"."order_lines" y on y."order_id" = v_id and y."position" = (g.value ->> 'position')::integer) is null then 'lineage' else 'copy' end, null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select p_tenant, 'created_from', 'order', v_id::text, p_attrs #>> '{origin,type}', p_attrs #>> '{origin,id}', auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'order' and x."source_id" = v_id::text
    );
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."number" as number, x."customer_id" as customer, x."status" as status, x."currency" as currency, x."total" as total, x."paid_total" as paid_total, x."refunded_total" as refunded_total, x."tax_total" as tax_total, x."tax_inclusive" as tax_inclusive, x."invoice_number" as invoice_number, x."placed_at" as placed_at into v_order from "better_supabase"."orders" x where x."id" = v_id;
  if not coalesce((p_attrs ->> 'draft')::boolean, false) then
  for v_line in
    select x."id" as id, x."variant_id" as variant, x."quantity" as quantity, cv."allow_backorder" as backorder
    from "better_supabase"."order_lines" x join "better_supabase"."product_variants" cv on cv."id" = x."variant_id"
    where x."order_id" = v_order.id and cv."track_inventory"
    order by x."position"
  loop
    v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  v_allocation := "better_supabase"."allocate_stock"(v_order.tenant, v_line.variant, p_location, v_line.quantity::numeric, 'order', v_order.id::text, v_line.id::text, v_line.backorder);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    update "better_supabase"."order_lines" x set "location_id" = (v_allocation ->> 'locationId')::uuid,
      "backordered" = (v_allocation ->> 'backordered')::numeric > 0
    where x."id" = v_line.id;
  end loop;
  end if;
  if coalesce((p_attrs ->> 'draft')::boolean, false) then
    perform "better_supabase".emit_event('order.drafted', jsonb_build_object('organizationId', v_order.tenant, 'subjectType', 'order', 'subjectId', v_order.id::text, 'id', v_order.id, 'number', v_order.number, 'customerId', v_order.customer, 'currency', v_order.currency, 'total', v_order.total::text, 'units', (select coalesce(sum(l."quantity"), 0)::text from "better_supabase"."order_lines" l where l."order_id" = v_order.id)), 'orders/' || v_order.id::text, (v_order.tenant)::text, null, 'better-supabase/orders');
  else
    perform "better_supabase".emit_event('order.placed', jsonb_build_object('organizationId', v_order.tenant, 'subjectType', 'order', 'subjectId', v_order.id::text, 'id', v_order.id, 'number', v_order.number, 'customerId', v_order.customer, 'currency', v_order.currency, 'subtotal', (p_attrs ->> 'subtotal'), 'discountTotal', (p_attrs ->> 'discountTotal'), 'shippingTotal', (p_attrs ->> 'shippingTotal'), 'taxTotal', (p_attrs ->> 'taxTotal'), 'total', v_order.total::text, 'units', (select coalesce(sum(l."quantity"), 0)::text from "better_supabase"."order_lines" l where l."order_id" = v_order.id)), 'orders/' || v_order.id::text, (v_order.tenant)::text, null, 'better-supabase/orders');
  end if;
  return "better_supabase"."order_json"(v_id) || jsonb_build_object('created', true)
    || case when v_warnings is null then '{}'::jsonb else jsonb_build_object('warnings', v_warnings) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.order_from_quote (
  quote uuid,
  attrs jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quote record;
  v_lines jsonb;
  v_taken jsonb;
  v_attrs jsonb := coalesce(order_from_quote.attrs, '{}'::jsonb);
begin
  select * into v_quote from "better_supabase"."quotes" x where x."id" = order_from_quote.quote;
  if v_quote."id" is null or not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'orders.manage'), false)) then
    raise exception 'no such quote you can order' using errcode = 'P0002', hint = 'ORDERS_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'accepted' then
    raise exception 'only an accepted quote becomes an order' using errcode = '55000', hint = 'ORDERS_QUOTE_NOT_ACCEPTED';
  end if;
  if (v_attrs ? 'orderDiscount' and coalesce(v_attrs ->> 'orderDiscount', '') !~ '^[0-9]{1,18}$') or (v_attrs ? 'deposit' and coalesce(v_attrs ->> 'deposit', '') !~ '^[0-9]{1,18}$') then
    raise exception 'amounts are minor units of zero or more' using errcode = '22023', hint = 'ORDERS_AMOUNT_INVALID';
  end if;
  if nullif(v_attrs ->> 'externalId', '') is not null and nullif(v_attrs ->> 'source', '') is null then
    raise exception 'attrs.externalId needs attrs.source, the system the id comes from' using errcode = '22023', hint = 'ORDERS_SOURCE_REQUIRED';
  end if;
  if v_attrs -> 'party' is not null and (nullif(v_attrs #>> '{party,type}', '') is null or nullif(v_attrs #>> '{party,id}', '') is null) then
    raise exception 'attrs.party is { type, id }' using errcode = '22023', hint = 'ORDERS_PARTY_INVALID';
  end if;
  if v_attrs ? 'orderDiscount' then
    raise exception 'an order from a quote takes the quote''s discounts, not attrs.orderDiscount' using errcode = '22023', hint = 'ORDERS_FIELD_UNSUPPORTED';
  end if;
  if (v_quote."variant_of" is not null or exists (select 1 from "better_supabase"."quotes" s where s."variant_of" = v_quote."id"))
    and not v_quote."is_selected" then
    raise exception 'this quote is one of several variants; select a variant first' using errcode = '55000', hint = 'QUOTE_VARIANT_NOT_SELECTED';
  end if;
  if exists (select 1 from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues")
    and x."quantity" <> round(x."quantity", 0)) then
    raise exception 'an order line has at most 0 decimals (options.quantityScale); the quote has a line with more' using errcode = '22023', hint = 'ORDERS_QUANTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', cv."id", 'productId', cp."id", 'sku', coalesce(cv."sku", ''), 'title', x."description",
      'quantity', x."quantity", 'unitAmount', x."unit_amount"::text,
      'subtotal', s.subtotal::text, 'discount', s.discount::text,
      'tax', (case when v_quote."prices_include_tax" then (s.subtotal - s.discount) - round((s.subtotal - s.discount) * 10000.0 / (10000 + s.rate))
        else round((s.subtotal - s.discount) * s.rate / 10000.0) end)::bigint::text,
      'total', (s.subtotal - s.discount)::text,
      'requiresShipping', coalesce(cp."kind" = 'physical', false)) || case when x."unit" is null then '{}'::jsonb else jsonb_build_object('unit', x."unit"::text) end order by x."position", x."id"), '[]'::jsonb)
  into v_lines
  from "better_supabase"."quote_lines" x
  cross join lateral (select round(x."quantity" * x."unit_amount")::bigint as subtotal,
    (round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0) + least(coalesce(x."discount_amount", 0), greatest(round(x."quantity" * x."unit_amount") - round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0), 0)))::bigint as discount,
    x."tax_rate_bps" as rate) s
  left join "better_supabase"."product_variants" cv on x."product_type"::text = 'product_variant' and x."product_id" ~* '^[0-9a-f-]{36}$' and cv."id" = x."product_id"::uuid and cv."tenant_id" = v_quote."tenant_id"
  left join "better_supabase"."products" cp on cp."id" = cv."product_id"
  where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0;

  select jsonb_agg(jsonb_build_object('sourceLineId', y.id, 'quantity', y.quantity, 'position', y.n)) into v_taken
  from (
    select x."id" as id, x."quantity" as quantity, row_number() over (order by x."position", x."id") as n
    from "better_supabase"."quote_lines" x
    where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0
  ) y;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'the quote has no lines to order' using errcode = '55000', hint = 'ORDERS_LINES_INVALID';
  end if;
  return "better_supabase"."order_from_document"(v_quote."tenant_id", v_attrs || jsonb_build_object(
    'currency', v_quote."currency", 'taxInclusive', v_quote."prices_include_tax",
    'subtotal', v_quote."list_total"::text, 'discountTotal', v_quote."discount_total"::text, 'shippingTotal', '0',
    'taxTotal', v_quote."tax_total"::text, 'total', v_quote."total"::text,
    'origin', jsonb_build_object('type', 'quote', 'id', v_quote."id"::text, 'lines', v_taken), 'quoteId', v_quote."id"),
    v_lines, nullif(v_attrs ->> 'locationId', '')::uuid);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.pick_list_task (
  pick_list_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."pick_lists";
  v_task uuid;
begin
  select * into v_row from "better_supabase"."pick_lists" x where x."id" = pick_list_task.pick_list_id and x."task_id" is null for update;
  if not found then
    return;
  end if;
  v_task := ("better_supabase"."create_work_item"(v_row."tenant_id",
    jsonb_build_object('title', 'Pick ' || replace(v_row."document_type", '_', ' ') || ' ' || v_row."document_id"),
    case when v_row."assignee_id" is null then '{}'::uuid[] else array[v_row."assignee_id"] end
  ) ->> 'id')::uuid;
  update "better_supabase"."pick_lists" x set "task_id" = v_task where x."id" = v_row."id";
  perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'pick_list', v_row."id"::text, 'work_item', v_task::text, null, 'lineage', null);
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "created_by")
    select v_row."tenant_id", 'created_from', 'work_item', v_task::text, 'pick_list', v_row."id"::text, auth.uid()
    where not exists (
      select 1 from "better_supabase"."relations" x
      where x."kind" = 'created_from' and x."source_type" = 'work_item' and x."source_id" = v_task::text
    );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.place_purchase_order (
  purchase_order uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
  v_number text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency, x."exchange_rate" as exchange_rate,
    coalesce(x."origin_type" = 'order', false) and x."origin_id" is not null as drop_ship
  into v_row from "better_supabase"."purchase_orders" x where x."id" = place_purchase_order.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.read'), false)) then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status <> 'draft' then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = place_purchase_order.purchase_order) then
    raise exception 'a purchase order needs a line before it is placed' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_EMPTY';
  end if;
  if v_row.supplier_id is not null and exists (select 1 from (select p."supplier_status" from "better_supabase"."companies" p where p."id" = better_supabase.try_column_type(v_row.supplier_id, (null::"better_supabase"."companies")."id") and p."tenant_id" = v_row.tenant and p."merged_into" is null union all select p."supplier_status" from "better_supabase"."people" p where p."id" = better_supabase.try_column_type(v_row.supplier_id, (null::"better_supabase"."people")."id") and p."tenant_id" = v_row.tenant and p."merged_into" is null) s(status) where s.status = 'blocked') then
    raise exception 'the supplier is blocked and can''t get a purchase order' using errcode = '55000', hint = 'PURCHASE_ORDER_SUPPLIER_BLOCKED';
  end if;
  select x."number" into v_number from "better_supabase"."purchase_orders" x where x."id" = place_purchase_order.purchase_order;
  if v_number is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row.tenant::text || ':inventory:purchase_order', 0));
    select (coalesce(max(case when y."number" ~ '^[0-9]{1,15}$' then y."number"::bigint end), 0) + 1)::text into v_number
    from "better_supabase"."purchase_orders" y where y."tenant_id" = v_row.tenant;
  end if;
  insert into "better_supabase"."stock_levels" as x ("tenant_id", "variant_id", "location_id", "incoming")
  select v_row.tenant, y."variant_id", v_row.location, sum(y."quantity_ordered")
  from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = place_purchase_order.purchase_order
  group by y."variant_id"
  on conflict ("variant_id", "location_id") do update
    set "incoming" = x."incoming" + excluded."incoming", "updated_at" = now();
  update "better_supabase"."purchase_orders" x set "status" = 'ordered', "placed_at" = now(), "number" = v_number, "updated_at" = now()
  where x."id" = place_purchase_order.purchase_order;
  perform "better_supabase".emit_event('purchase_order.placed', jsonb_build_object('organizationId', v_row.tenant, 'id', place_purchase_order.purchase_order, 'locationId', v_row.location, 'status', 'ordered', 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || place_purchase_order.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.purchase_order_from_order (
  order_id      uuid,
  supplier_id   text,
  supplier_type text DEFAULT 'company'::text,
  location      uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_location uuid := purchase_order_from_order.location;
  v_lines jsonb;
  v_purchase jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."currency" as currency, x."shipping_address" as ship_to
  into v_order from "better_supabase"."orders" x where x."id" = purchase_order_from_order.order_id;
  if not found or not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_order.tenant, 'orders.read'), false)) then
    raise exception 'order not found' using errcode = 'P0002', hint = 'ORDERS_ORDER_NOT_FOUND';
  end if;
  if purchase_order_from_order.supplier_id is null then
    raise exception 'a drop-ship purchase order names its supplier' using errcode = '22023', hint = 'INVENTORY_SUPPLIER_INVALID';
  end if;
  v_location := coalesce(v_location, (select l."location_id" from "better_supabase"."order_lines" l where l."order_id" = v_order.id and l."location_id" is not null limit 1), (select y."id" from "better_supabase"."inventory_locations" y
    where y."tenant_id" = v_order.tenant and y."active" order by y."code" limit 1));
  select jsonb_agg(jsonb_build_object('variantId', g.variant, 'quantity', g.quantity::text, 'unitCost', g.unit_cost::text)) into v_lines
  from (
    select l."variant_id" as variant, sum(l."quantity") as quantity, max(coalesce((select round(y."average_cost")::bigint from "better_supabase"."stock_items" y where y."variant_id" = l."variant_id" and y."currency" = v_order.currency), 0)) as unit_cost
    from "better_supabase"."order_lines" l where l."order_id" = v_order.id and l."variant_id" is not null
    group by 1
  ) g;
  if v_lines is null then
    raise exception 'the order has no catalog lines to buy' using errcode = '55000', hint = 'ORDERS_CART_EMPTY';
  end if;
  v_purchase := "better_supabase"."upsert_purchase_order"(v_order.tenant, null, v_location, purchase_order_from_order.supplier_type,
    purchase_order_from_order.supplier_id, v_order.currency, null, v_lines, 'Drop ship');
  update "better_supabase"."purchase_orders" x set "ship_to" = v_order.ship_to, "origin_type" = 'order', "origin_id" = v_order.id::text
  where x."id" = (v_purchase ->> 'id')::uuid;
  perform "better_supabase"."record_document_flow"(v_order.tenant, 'order', v_order.id::text, 'purchase_order', v_purchase ->> 'id', null, 'lineage', null);
  return v_purchase || jsonb_build_object('orderId', v_order.id, 'shipTo', v_order.ship_to);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.purchase_order_from_requisitions (
  requisitions  uuid[],
  supplier_type text   DEFAULT NULL::text,
  supplier_id   text   DEFAULT NULL::text,
  currency      text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_location uuid;
  v_supplier_type text := purchase_order_from_requisitions.supplier_type;
  v_supplier_id text := purchase_order_from_requisitions.supplier_id;
  v_currency text := upper(purchase_order_from_requisitions.currency);
  v_lines jsonb;
  v_order jsonb;
  v_requisition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if coalesce(cardinality(purchase_order_from_requisitions.requisitions), 0) = 0 then
    raise exception 'name at least one requisition' using errcode = '22023', hint = 'INVENTORY_REQUISITION_NOT_FOUND';
  end if;
  perform 1 from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions) for update;
  if (select count(*) from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions))
    <> (select count(distinct r) from unnest(purchase_order_from_requisitions.requisitions) r) then
    raise exception 'purchase requisition not found' using errcode = 'P0002', hint = 'INVENTORY_REQUISITION_NOT_FOUND';
  end if;
  -- Another organization's requisition answers as one that doesn't exist, before
  -- the mixed check could tell the two apart.
  if auth.role() <> 'service_role' and exists (select 1 from "better_supabase"."purchase_requisitions" x
      where x."id" = any (purchase_order_from_requisitions.requisitions)
        and not coalesce(better_supabase.can('tenant', x."tenant_id", 'inventory.read'), false)) then
    raise exception 'purchase requisition not found' using errcode = 'P0002', hint = 'INVENTORY_REQUISITION_NOT_FOUND';
  end if;
  if (select count(distinct x."tenant_id") + count(distinct x."location_id") from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions)) <> 2 then
    raise exception 'requisitions on one purchase order share an organization and a location' using errcode = '22023', hint = 'INVENTORY_REQUISITION_MIXED';
  end if;
  select x."tenant_id", x."location_id" into v_tenant, v_location
  from "better_supabase"."purchase_requisitions" x where x."id" = purchase_order_from_requisitions.requisitions[1];
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'inventory.read'), false)) then
    raise exception 'purchase requisition not found' using errcode = 'P0002', hint = 'INVENTORY_REQUISITION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions) and x."status" <> 'approved') then
    raise exception 'only approved requisitions become a purchase order' using errcode = '55000', hint = 'INVENTORY_REQUISITION_STATUS';
  end if;
  if v_supplier_id is null then
    select min(x."supplier_type"), min(x."supplier_id") into v_supplier_type, v_supplier_id
    from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions)
    having count(distinct coalesce(x."supplier_type", '') || ':' || coalesce(x."supplier_id", '')) = 1;
  end if;
  if v_currency is null then
    select min(x."currency") into v_currency
    from "better_supabase"."purchase_requisitions" x where x."id" = any (purchase_order_from_requisitions.requisitions)
    having count(distinct x."currency") = 1;
  end if;
  select jsonb_agg(jsonb_build_object('variantId', y.variant, 'quantity', y.quantity::text, 'unitCost', y.unit_cost::text)) into v_lines
  from (
    select l."variant_id" as variant, sum(l."quantity") as quantity, coalesce(max(l."unit_cost"), 0) as unit_cost
    from "better_supabase"."purchase_requisition_lines" l where l."requisition_id" = any (purchase_order_from_requisitions.requisitions)
    group by 1
  ) y;
  v_order := "better_supabase"."upsert_purchase_order"(v_tenant, null, v_location, v_supplier_type, v_supplier_id, v_currency, null, v_lines, null);
  update "better_supabase"."purchase_requisitions" x set "status" = 'ordered', "purchase_order_id" = (v_order ->> 'id')::uuid, "updated_at" = now()
  where x."id" = any (purchase_order_from_requisitions.requisitions);
  foreach v_requisition in array purchase_order_from_requisitions.requisitions loop
    perform "better_supabase"."record_document_flow"(v_tenant, 'purchase_requisition', v_requisition::text, 'purchase_order', v_order ->> 'id', null, 'lineage', null);
  end loop;
  return v_order;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.receive_purchase_order (
  purchase_order uuid,
  lines          jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
  v_line record;
  v_location uuid;
  v_cost numeric;
  v_currency text;
  v_backordered numeric;
  v_status text;
  v_receipt uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency, x."exchange_rate" as exchange_rate,
    coalesce(x."origin_type" = 'order', false) and x."origin_id" is not null as drop_ship
  into v_row from "better_supabase"."purchase_orders" x where x."id" = receive_purchase_order.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.read'), false)) then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status not in ('ordered', 'partially_received') then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if jsonb_typeof(receive_purchase_order.lines) is distinct from 'array' or jsonb_array_length(receive_purchase_order.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(receive_purchase_order.lines) e
      where jsonb_typeof(e) <> 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        or case when coalesce(e ->> 'quantity', '') ~ '^[0-9]{1,14}([.][0-9]{1,6})?$' then (e ->> 'quantity')::numeric <= 0 else true end
        or coalesce(e ->> 'locationId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'lines must be a non-empty list with a lineId and a positive quantity each' using errcode = '22023', hint = 'INVENTORY_LINES_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(receive_purchase_order.lines) e
    where e ->> 'locationId' is not null and not exists (select 1 from "better_supabase"."inventory_locations" x where x."id" = (e ->> 'locationId')::uuid and x."tenant_id" = v_row.tenant)
  ) then
    raise exception 'location not found in this organization' using errcode = 'P0002', hint = 'INVENTORY_LOCATION_NOT_FOUND';
  end if;
  v_location := coalesce((receive_purchase_order.lines -> 0 ->> 'locationId')::uuid, v_row.location);
  insert into "better_supabase"."inventory_receipts" ("tenant_id", "purchase_order_id", "location_id")
  values (v_row.tenant, receive_purchase_order.purchase_order, v_location)
  returning "id" into v_receipt;
  for v_line in
    select y."id" as id, y."variant_id" as variant, y."quantity_ordered" - y."quantity_canceled" as ordered,
      y."quantity_received" as received, (e ->> 'quantity')::numeric as quantity, y."unit_cost" as unit_cost,
      jsonb_strip_nulls(jsonb_build_object('lot', e -> 'lot', 'lotId', e -> 'lotId', 'binId', e -> 'binId', 'serials', e -> 'serials', 'country', e -> 'country', 'netMassKg', e -> 'netMassKg', 'locationId', e -> 'locationId')) as detail,
      coalesce((e ->> 'locationId')::uuid, v_row.location) as location
    from jsonb_array_elements(receive_purchase_order.lines) with ordinality as i(e, n)
    left join "better_supabase"."purchase_order_lines" y on y."id" = (e ->> 'lineId')::uuid and y."purchase_order_id" = receive_purchase_order.purchase_order
    order by i.n
  loop
    if v_line.id is null then
      raise exception 'a line isn''t on this purchase order' using errcode = 'P0002', hint = 'INVENTORY_LINE_NOT_FOUND';
    end if;
    -- An earlier line of this call may have received the same order line.
    select y."quantity_received" into v_line.received from "better_supabase"."purchase_order_lines" y where y."id" = v_line.id;
    if v_line.received + v_line.quantity > v_line.ordered then
      raise exception 'a line would receive more than was ordered' using errcode = '22023', hint = 'INVENTORY_OVER_RECEIPT';
    end if;
    update "better_supabase"."purchase_order_lines" y set "quantity_received" = y."quantity_received" + v_line.quantity where y."id" = v_line.id;
    update "better_supabase"."stock_levels" x set "incoming" = greatest(x."incoming" - v_line.quantity, 0), "updated_at" = now()
    where x."variant_id" = v_line.variant and x."location_id" = v_row.location;
    v_cost := v_line.unit_cost;
    v_currency := v_row.currency;
    if v_row.exchange_rate is not null then
      select y."currency" into v_currency from "better_supabase"."stock_items" y
      where y."variant_id" = v_line.variant and y."costing" <> 'none' and y."currency" <> v_row.currency;
      if found then
        v_cost := round(v_line.unit_cost * v_row.exchange_rate * power(10::numeric, "better_supabase"."currency_minor_units"(v_currency) - "better_supabase"."currency_minor_units"(v_row.currency)), 6);
      else
        v_currency := v_row.currency;
      end if;
    end if;
    if v_row.drop_ship then
      perform "better_supabase"."receive_drop_ship"(receive_purchase_order.purchase_order, v_line.variant, v_line.quantity);
    else
      perform "better_supabase"."move_stock"(v_row.tenant, v_line.variant, v_line.location, v_line.quantity, 'receipt', 'purchase_order', receive_purchase_order.purchase_order::text, null, v_line.detail || jsonb_build_object('unitCost', v_cost::text, 'currency', v_currency::text));
    end if;
    insert into "better_supabase"."inventory_receipt_lines" ("tenant_id", "receipt_id", "purchase_order_line_id", "variant_id", "quantity", "unit_cost", "detail")
    values (v_row.tenant, v_receipt, v_line.id, v_line.variant, v_line.quantity, v_line.unit_cost, nullif(v_line.detail, '{}'::jsonb));
  end loop;
  select coalesce(sum(y."quantity_ordered" - y."quantity_canceled" - y."quantity_received"), 0) into v_backordered
  from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = receive_purchase_order.purchase_order;
  v_status := case when v_backordered = 0 then 'received' else 'partially_received' end;
  update "better_supabase"."purchase_orders" x set "status" = v_status, "updated_at" = now()
  where x."id" = receive_purchase_order.purchase_order;
  perform "better_supabase".emit_event('purchase_order.received', jsonb_build_object('organizationId', v_row.tenant, 'id', receive_purchase_order.purchase_order, 'locationId', v_location, 'status', v_status, 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || receive_purchase_order.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  perform "better_supabase".emit_event('inventory_receipt.created', jsonb_build_object('organizationId', v_row.tenant, 'id', v_receipt, 'purchaseOrderId', receive_purchase_order.purchase_order, 'locationId', v_location, 'inspectionId', null), 'inventory-receipts/' || v_receipt::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return jsonb_build_object('status', v_status, 'backordered', v_backordered, 'receiptId', v_receipt);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_document_flow (
  tenant      uuid,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  lines       jsonb  DEFAULT NULL::jsonb,
  kind        text   DEFAULT 'copy'::text,
  amount      bigint DEFAULT NULL::bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    perform "better_supabase".emit_event('document_link.created', jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"), 'document-links/' || v_link."id"::text, (v_link."tenant_id")::text, null, 'better-supabase/document-links');
  perform better_supabase.audit_event(
    event_type => 'document_link.created',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'created a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    perform "better_supabase".emit_event('document_link.created', jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"), 'document-links/' || v_link."id"::text, (v_link."tenant_id")::text, null, 'better-supabase/document-links');
  perform better_supabase.audit_event(
    event_type => 'document_link.created',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'created a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.release_links_for (
  tenant   uuid,
  doc_type text,
  doc_id   text,
  reason   text DEFAULT NULL::text
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    perform "better_supabase".emit_event('document_link.released', jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"), 'document-links/' || v_link."id"::text, (v_link."tenant_id")::text, null, 'better-supabase/document-links');
  perform better_supabase.audit_event(
    event_type => 'document_link.released',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'released a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
  end loop;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.request_subject_export (
  subject_type text,
  subject_id   text,
  format       text DEFAULT 'ndjson'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_rows jsonb;
  v_fields jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  case request_subject_export.subject_type
    when 'message' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."messages" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.messages';
      v_reveal := 'messages_reveal';
      v_reveal_schema := 'better_supabase';
    when 'conversation' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."conversations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.conversations';
      v_reveal := 'conversations_reveal';
      v_reveal_schema := 'better_supabase';
    when 'channel' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."channels" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.channels';
      v_reveal := 'channels_reveal';
      v_reveal_schema := 'better_supabase';
    when 'company' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."companies" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.companies';
      v_reveal := 'companies_reveal';
      v_reveal_schema := 'better_supabase';
    when 'person' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."people" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.people';
      v_reveal := 'people_reveal';
      v_reveal_schema := 'better_supabase';
    when 'deal' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."deals" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.deals';
      v_reveal := 'deals_reveal';
      v_reveal_schema := 'better_supabase';
    when 'course' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."courses" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.courses';
      v_reveal := 'courses_reveal';
      v_reveal_schema := 'better_supabase';
    when 'post' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."posts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.posts';
      v_reveal := 'posts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'activity' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."activities" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.activities';
      v_reveal := 'activities_reveal';
      v_reveal_schema := 'better_supabase';
    when 'quote' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."quotes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.quotes';
      v_reveal := 'quotes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_item' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_items" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_items';
      v_reveal := 'work_items_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_project' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_projects" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_projects';
      v_reveal := 'work_projects_reveal';
      v_reveal_schema := 'better_supabase';
    when 'employee' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."employees" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.employees';
      v_reveal := 'employees_reveal';
      v_reveal_schema := 'better_supabase';
    when 'ledger_account' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."ledger_accounts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.ledger_accounts';
      v_reveal := 'ledger_accounts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'invoice' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."invoices" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.invoices';
      v_reveal := 'invoices_reveal';
      v_reveal_schema := 'better_supabase';
    when 'product' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."products" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.products';
      v_reveal := 'products_reveal';
      v_reveal_schema := 'better_supabase';
    when 'product_variant' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."product_variants" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.product_variants';
      v_reveal := 'product_variants_reveal';
      v_reveal_schema := 'better_supabase';
    when 'rfq' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."rfqs" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.rfqs';
      v_reveal := 'rfqs_reveal';
      v_reveal_schema := 'better_supabase';
    when 'till' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."tills" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.tills';
      v_reveal := 'tills_reveal';
      v_reveal_schema := 'better_supabase';
    when 'order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.orders';
      v_reveal := 'orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'calendar_event' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."calendar_events" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.calendar_events';
      v_reveal := 'calendar_events_reveal';
      v_reveal_schema := 'better_supabase';
    when 'booking' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."bookings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.bookings';
      v_reveal := 'bookings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'asset' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."assets" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.assets';
      v_reveal := 'assets_reveal';
      v_reveal_schema := 'better_supabase';
    when 'asset_location' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."asset_locations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.asset_locations';
      v_reveal := 'asset_locations_reveal';
      v_reveal_schema := 'better_supabase';
    when 'lease' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."leases" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.leases';
      v_reveal := 'leases_reveal';
      v_reveal_schema := 'better_supabase';
    when 'rental' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."rentals" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.rentals';
      v_reveal := 'rentals_reveal';
      v_reveal_schema := 'better_supabase';
    when 'financing_agreement' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."financing_agreements" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.financing_agreements';
      v_reveal := 'financing_agreements_reveal';
      v_reveal_schema := 'better_supabase';
    when 'subscription' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."subscriptions" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.subscriptions';
      v_reveal := 'subscriptions_reveal';
      v_reveal_schema := 'better_supabase';
    when 'value_wallet' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."value_wallets" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.value_wallets';
      v_reveal := 'value_wallets_reveal';
      v_reveal_schema := 'better_supabase';
    when 'expense_report' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."expense_reports" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.expense_reports';
      v_reveal := 'expense_reports_reveal';
      v_reveal_schema := 'better_supabase';
    when 'expense_line' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."expense_lines" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.expense_lines';
      v_reveal := 'expense_lines_reveal';
      v_reveal_schema := 'better_supabase';
    when 'donation_fund' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."donation_funds" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.donation_funds';
      v_reveal := 'donation_funds_reveal';
      v_reveal_schema := 'better_supabase';
    when 'warranty_claim' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."warranty_claims" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.warranty_claims';
      v_reveal := 'warranty_claims_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_orders';
      v_reveal := 'work_orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'shipment' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."shipments" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.shipments';
      v_reveal := 'shipments_reveal';
      v_reveal_schema := 'better_supabase';
    when 'contract' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."contracts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.contracts';
      v_reveal := 'contracts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'control' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."controls" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.controls';
      v_reveal := 'controls_reveal';
      v_reveal_schema := 'better_supabase';
    when 'compliance_policy' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."compliance_policies" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.compliance_policies';
      v_reveal := 'compliance_policies_reveal';
      v_reveal_schema := 'better_supabase';
    when 'qualification_type' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."qualification_types" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.qualification_types';
      v_reveal := 'qualification_types_reveal';
      v_reveal_schema := 'better_supabase';
    when 'risk' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."risks" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.risks';
      v_reveal := 'risks_reveal';
      v_reveal_schema := 'better_supabase';
    when 'case' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."cases" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.cases';
      v_reveal := 'cases_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspections" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspections';
      v_reveal := 'inspections_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection_program' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspection_programs" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspection_programs';
      v_reveal := 'inspection_programs_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection_finding' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspection_findings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspection_findings';
      v_reveal := 'inspection_findings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'form' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."forms" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.forms';
      v_reveal := 'forms_reveal';
      v_reveal_schema := 'better_supabase';
    when 'meeting' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."meetings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.meetings';
      v_reveal := 'meetings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'meeting_decision' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."meeting_decisions" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.meeting_decisions';
      v_reveal := 'meeting_decisions_reveal';
      v_reveal_schema := 'better_supabase';
    when 'maintenance_plan' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."maintenance_plans" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.maintenance_plans';
      v_reveal := 'maintenance_plans_reveal';
      v_reveal_schema := 'better_supabase';
    when 'dam_usage_right' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."dam_usage_rights" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.dam_usage_rights';
      v_reveal := 'dam_usage_rights_reveal';
      v_reveal_schema := 'better_supabase';
    when 'lims_sample' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."lims_samples" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.lims_samples';
      v_reveal := 'lims_samples_reveal';
      v_reveal_schema := 'better_supabase';
    when 'tax_code' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."tax_codes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.tax_codes';
      v_reveal := 'tax_codes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'production_order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."production_orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.production_orders';
      v_reveal := 'production_orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_center' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_centers" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_centers';
      v_reveal := 'work_centers_reveal';
      v_reveal_schema := 'better_supabase';
    when 'bank_account' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."bank_accounts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.bank_accounts';
      v_reveal := 'bank_accounts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'care_plan' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."care_plans" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.care_plans';
      v_reveal := 'care_plans_reveal';
      v_reveal_schema := 'better_supabase';
    when 'incident' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."incidents" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.incidents';
      v_reveal := 'incidents_reveal';
      v_reveal_schema := 'better_supabase';
    when 'advisory' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."advisories" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.advisories';
      v_reveal := 'advisories_reveal';
      v_reveal_schema := 'better_supabase';
    when 'advisory_product' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."advisory_products" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.advisory_products';
      v_reveal := 'advisory_products_reveal';
      v_reveal_schema := 'better_supabase';
    when 'vulnerability' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."vulnerabilities" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.vulnerabilities';
      v_reveal := 'vulnerabilities_reveal';
      v_reveal_schema := 'better_supabase';
    when 'content_entry' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."content_entries" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.content_entries';
      v_reveal := 'content_entries_reveal';
      v_reveal_schema := 'better_supabase';
    when 'document' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."documents" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.documents';
      v_reveal := 'documents_reveal';
      v_reveal_schema := 'better_supabase';
    when 'customer' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."customers" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.customers';
      v_reveal := 'customers_reveal';
      v_reveal_schema := 'public';
    when 'drive_node' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."drive_nodes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.drive_nodes';
      v_reveal := 'drive_nodes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'organization' then
      select to_jsonb(s.*), s."id" into v_record, v_tenant
      from "public"."organizations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.organizations';
      v_reveal := 'organizations_reveal';
      v_reveal_schema := 'public';
    when 'application' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."applications" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.applications';
      v_reveal := 'applications_reveal';
      v_reveal_schema := 'better_supabase';
    when 'change_request' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."change_requests" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.change_requests';
      v_reveal := 'change_requests_reveal';
      v_reveal_schema := 'public';
    when 'project' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."projects" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.projects';
      v_reveal := 'projects_reveal';
      v_reveal_schema := 'public';
    when 'task' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."tasks" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.tasks';
      v_reveal := 'tasks_reveal';
      v_reveal_schema := 'public';
    else
      raise exception 'subject_type is not a record type in config.recordTypes' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end case;
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."notification_events" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.notification_events', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."notification_subscriptions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.notification_subscriptions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*) - array['token_hash', 'secret', 'secret_id', 'previous_secret', 'previous_secret_id']::text[]) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."incoming_webhooks" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.incoming_webhooks', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."guest_grants" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.guest_grants', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."attachments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.attachments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."enrollments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.enrollments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."workflow_runs" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.workflow_runs', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."workflow_start_requests" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.workflow_start_requests', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*) - array['search_tsv']::text[]) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."ai_chats" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.ai_chats', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."knowledge_documents" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.knowledge_documents', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."memories" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.memories', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."taggings" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.taggings', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."status_history" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.status_history', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."status_stages" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.status_stages', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."subject_lifecycles" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.subject_lifecycles', v_rows);
  end if;
  if v_tenant is not null then
    v_fields := coalesce("better_supabase"."get_field_values"(v_tenant, request_subject_export.subject_type, request_subject_export.subject_id), '[]'::jsonb);
    select coalesce(jsonb_agg(((to_jsonb(t.*)) || jsonb_build_object('value_text', f.value ->> 'text')) order by t.ctid), '[]'::jsonb) into v_rows
    from "better_supabase"."field_values" t
    join jsonb_array_elements(v_fields) f on f.value ->> 'id' = t."id"::text
    where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object('better_supabase.field_values', v_rows);
    end if;
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*) - array['token_hash', 'password_hash']::text[]) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."share_links" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.share_links', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."recurrence_rules" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.recurrence_rules', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."reminders" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.reminders', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."import_records" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.import_records', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."import_dry_run_keys" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.import_dry_run_keys', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."subject_members" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.subject_members', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."calendar_events" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.calendar_events', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."booking_loan_cars" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.booking_loan_cars', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."versions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.versions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."trash_items" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.trash_items', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."reactions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.reactions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."reaction_scores" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.reaction_scores', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."approval_requests" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.approval_requests', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."access_requests" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.access_requests', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."documents" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.documents', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."document_discounts" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.document_discounts', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."form_submissions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.form_submissions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."signature_requests" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.signature_requests', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."time_entries" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.time_entries', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."template_applications" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.template_applications', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."pipeline_stage_history" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.pipeline_stage_history', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."activity_subjects" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.activity_subjects', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."sla_clocks" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.sla_clocks', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."subject_collection_entries" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.subject_collection_entries', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."collection_favorites" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.collection_favorites', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."saved_items" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.saved_items', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."moderation_items" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.moderation_items', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."moderation_notices" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.moderation_notices', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."reviews" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.reviews', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."review_stats" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.review_stats', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."automation_evaluations" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.automation_evaluations', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."scores" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.scores', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."passes" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.passes', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."time_rates" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.time_rates', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."hours_cards" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.hours_cards', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."hours_approvals" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.hours_approvals', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."billing_charge_rules" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.billing_charge_rules', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."billing_charges" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.billing_charges', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."work_orders" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.work_orders', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."shipments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.shipments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."conversations" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.conversations', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."message_record_mentions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.message_record_mentions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."channels" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.channels', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."timeline_entries" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.timeline_entries', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."mail_thread_subjects" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.mail_thread_subjects', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."assignments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.assignments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."field_changes" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.field_changes', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."acknowledgement_assignments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.acknowledgement_assignments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."acknowledgements" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.acknowledgements', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."acknowledgement_notices" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.acknowledgement_notices', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."consents" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.consents', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."consent_signals" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.consent_signals', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."consent_receipts" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.consent_receipts', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."observations" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.observations', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."medication_orders" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.medication_orders', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."care_plans" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.care_plans', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."funding_awards" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.funding_awards', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."care_alerts" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.care_alerts', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."deadlines" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.deadlines', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."commission_assignments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.commission_assignments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."prescriptions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.prescriptions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."record_shares" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.record_shares', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."payments" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.payments', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."campaign_recipients" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.campaign_recipients', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."campaign_conversions" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.campaign_conversions', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."calls" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.calls', v_rows);
  end if;
  select coalesce(jsonb_agg((to_jsonb(t.*)) order by t.ctid), '[]'::jsonb) into v_rows
  from "better_supabase"."connection_mappings" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.connection_mappings', v_rows);
  end if;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  perform "better_supabase".emit_event('data_export.requested', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.requested',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id")
  );
  return to_jsonb(v_row);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.time_from_work_order (
  work_order_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_posting record;
  v_journal record;
  v_entry jsonb;
  v_entries jsonb;
begin
  select * into v_order from "better_supabase"."work_orders" x where x."id" = time_from_work_order.work_order_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'dispatch.read'), false)) then
    raise exception 'no such work order you can bill' using errcode = 'P0002', hint = 'BILLABLE_TIME_WORK_ORDER_NOT_FOUND';
  end if;
  select * into v_posting from "better_supabase"."work_order_postings" x where x."work_order_id" = v_order."id";
  if v_posting."id" is null then
    raise exception 'post the work order before it is billed' using errcode = '55000', hint = 'BILLABLE_TIME_WORK_ORDER_NOT_POSTED';
  end if;
  select jsonb_agg(x."id" order by x."started_at", x."id") into v_entries
  from "better_supabase"."time_entries" x where x."id" in (select better_supabase.try_column_type(y."target_id", (null::"better_supabase"."time_entries")."id") from "better_supabase"."document_links" y where y."tenant_id" = v_order."tenant_id" and y."source_type" = 'work_order' and y."source_id" = v_order."id"::text
      and y."target_type" = 'time_entry' and y."released_at" is null);
  if v_entries is not null then
    return jsonb_build_object('workOrderId', v_order."id", 'entryIds', v_entries, 'created', false);
  end if;
  v_entries := '[]'::jsonb;
  for v_journal in
    select x."technician_id" as technician, z."started_at" as started_at, z."ended_at" as ended_at, z."kind" as kind
    from "better_supabase"."dispatch_booking_journals" z join "better_supabase"."dispatch_bookings" x on x."id" = z."booking_id"
    where x."work_order_id" = v_order."id" and z."billable" and z."ended_at" > z."started_at"
    order by z."started_at", z."id"
  loop
    v_entry := "better_supabase"."log_time"(tenant => v_order."tenant_id", started_at => v_journal.started_at, ended_at => v_journal.ended_at,
      subject_type => 'work_order', subject_id => v_order."id"::text, billable => true,
      note => case v_journal.kind when 'working' then 'Labor' else initcap(v_journal.kind) end || ' on ' || left(v_order."title", 200), user_id => v_journal.technician);
    perform "better_supabase"."record_document_flow"(v_order."tenant_id", 'work_order', v_order."id"::text, 'time_entry', v_entry ->> 'id', null, 'lineage', null);
    v_entries := v_entries || jsonb_build_array(v_entry ->> 'id');
  end loop;
  return jsonb_build_object('workOrderId', v_order."id", 'entryIds', v_entries, 'created', jsonb_array_length(v_entries) > 0);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.trace_document (
  tenant    uuid,
  doc_type  text,
  doc_id    text,
  direction text    DEFAULT 'sources'::text,
  max_depth integer DEFAULT 20
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$function$;

ALTER TABLE "better_supabase"."document_links"
  ADD CONSTRAINT "bsb_document_links_check2" CHECK (((source_line_id IS NULL) OR (kind = 'copy'::text))) NOT VALID;

ALTER TABLE "better_supabase"."document_links"
  ADD CONSTRAINT "bsb_document_links_kind_check" CHECK ((kind = ANY (ARRAY['copy'::text, 'lineage'::text]))) NOT VALID;

CREATE TRIGGER bsb_document_links_invoice
  BEFORE UPDATE OF status ON better_supabase.invoices
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('invoice', 'id', 'tenant_id', 'status', '["void"]');

CREATE TRIGGER bsb_document_links_order
  BEFORE UPDATE OF status ON better_supabase.orders
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('order', 'id', 'tenant_id', 'status', '["cancelled"]');

CREATE TRIGGER bsb_document_links_payment
  BEFORE UPDATE OF status ON better_supabase.payments
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('payment', 'id', 'tenant_id', 'status', '["failed","cancelled"]');

CREATE TRIGGER bsb_document_links_purchase_order
  BEFORE UPDATE OF status ON better_supabase.purchase_orders
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('purchase_order', 'id', 'tenant_id', 'status', '["cancelled"]');

CREATE TRIGGER bsb_document_links_quote
  BEFORE UPDATE OF status ON better_supabase.quotes
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('quote', 'id', 'tenant_id', 'status', '["withdrawn"]');

CREATE TRIGGER bsb_document_links_shipment
  BEFORE UPDATE OF status ON better_supabase.shipments
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('shipment', 'id', 'tenant_id', 'status', '["cancelled"]');

CREATE TRIGGER bsb_document_links_work_order
  BEFORE UPDATE OF status ON better_supabase.work_orders
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_cancel_guard('work_order', 'id', 'tenant_id', 'status', '["cancelled"]');

CREATE POLICY "bsb_document_links_read" ON "better_supabase"."document_links"
  FOR SELECT
  TO "authenticated"
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('document_links.read'::text) AS tenant_ids_with))) AND ((source_type <> ALL (ARRAY['message'::text,
    'conversation'::text,
    'channel'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('messages.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['company'::text, 'person'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with))))
    AND ((source_type <> 'deal'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('deals.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'course'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('courses.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'post'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('posts.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'activity'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('activities.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'quote'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('quotes.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['work_item'::text, 'work_project'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tasks.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'employee'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('employees.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'ledger_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('ledger.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'invoice'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('invoices.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['product'::text, 'product_variant'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('catalog.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'rfq'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rfqs.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'till'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tills.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('orders.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'calendar_event'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('calendar.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'booking'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('bookings.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['asset'::text, 'asset_location'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('assets.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'lease'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('leases.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'rental'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'financing_agreement'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('financing.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'subscription'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('subscriptions.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'value_wallet'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('stored_value.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['expense_report'::text, 'expense_line'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('expenses.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'donation_fund'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('donations.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'warranty_claim'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warranty.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'work_order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dispatch.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'shipment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('shipments.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'contract'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contracts.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['control'::text, 'compliance_policy'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('compliance.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'qualification_type'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('qualifications.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'risk'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('risks.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'case'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('cases.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['inspection'::text, 'inspection_program'::text, 'inspection_finding'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('inspections.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'form'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('forms.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['meeting'::text, 'meeting_decision'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('meetings.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'maintenance_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('maintenance.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'dam_usage_right'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dam.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'lims_sample'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('lims.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'tax_code'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tax.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['production_order'::text, 'work_center'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('manufacturing.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'bank_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('banking.read'::text) AS tenant_ids_with))))
    AND ((source_type <> 'care_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('care_plans.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'incident'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('incidents.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['advisory'::text, 'advisory_product'::text, 'vulnerability'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('advisories.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'content_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('content.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'document'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('documents.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'customer'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('customers.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'drive_node'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('drive.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'application'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('hiring.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['purchase_order'::text, 'purchase_requisition'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('inventory.read'::text)
    AS tenant_ids_with)))) AND
    ((source_type <> 'time_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('time_entries.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'pick_list'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warehouse.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'payment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('payments.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['message'::text, 'conversation'::text, 'channel'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('messages.read'::text)
    AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['company'::text, 'person'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with))))
    AND ((target_type <> 'deal'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('deals.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'course'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('courses.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'post'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('posts.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'activity'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('activities.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'quote'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('quotes.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['work_item'::text, 'work_project'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tasks.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'employee'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('employees.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'ledger_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('ledger.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'invoice'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('invoices.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['product'::text, 'product_variant'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('catalog.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'rfq'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rfqs.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'till'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tills.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('orders.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'calendar_event'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('calendar.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'booking'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('bookings.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['asset'::text, 'asset_location'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('assets.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'lease'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('leases.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'rental'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'financing_agreement'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('financing.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'subscription'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('subscriptions.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'value_wallet'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('stored_value.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['expense_report'::text, 'expense_line'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('expenses.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'donation_fund'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('donations.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'warranty_claim'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warranty.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'work_order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dispatch.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'shipment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('shipments.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'contract'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contracts.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['control'::text, 'compliance_policy'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('compliance.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'qualification_type'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('qualifications.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'risk'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('risks.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'case'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('cases.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['inspection'::text, 'inspection_program'::text, 'inspection_finding'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('inspections.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'form'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('forms.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['meeting'::text, 'meeting_decision'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('meetings.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'maintenance_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('maintenance.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'dam_usage_right'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dam.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'lims_sample'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('lims.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'tax_code'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tax.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['production_order'::text, 'work_center'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('manufacturing.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'bank_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('banking.read'::text) AS tenant_ids_with))))
    AND ((target_type <> 'care_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('care_plans.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'incident'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('incidents.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['advisory'::text, 'advisory_product'::text, 'vulnerability'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('advisories.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'content_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('content.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'document'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('documents.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'customer'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('customers.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'drive_node'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('drive.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'application'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('hiring.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['purchase_order'::text, 'purchase_requisition'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('inventory.read'::text)
    AS tenant_ids_with)))) AND
    ((target_type <> 'time_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('time_entries.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'pick_list'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warehouse.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'payment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('payments.read'::text) AS tenant_ids_with))))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."document_links"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR ((tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('document_links.read'::text) AS tenant_ids_with))) AND
    ((source_type <> ALL (ARRAY['message'::text, 'conversation'::text, 'channel'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('messages.read'::text)
    AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['company'::text, 'person'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with))))
    AND ((source_type <> 'deal'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('deals.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'course'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('courses.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'post'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('posts.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'activity'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('activities.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'quote'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('quotes.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['work_item'::text, 'work_project'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tasks.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'employee'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('employees.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'ledger_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('ledger.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'invoice'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('invoices.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['product'::text, 'product_variant'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('catalog.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'rfq'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rfqs.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'till'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tills.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('orders.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'calendar_event'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('calendar.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'booking'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('bookings.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['asset'::text, 'asset_location'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('assets.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'lease'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('leases.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'rental'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'financing_agreement'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('financing.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'subscription'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('subscriptions.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'value_wallet'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('stored_value.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['expense_report'::text, 'expense_line'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('expenses.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'donation_fund'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('donations.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'warranty_claim'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warranty.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'work_order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dispatch.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'shipment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('shipments.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'contract'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contracts.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['control'::text, 'compliance_policy'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('compliance.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'qualification_type'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('qualifications.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'risk'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('risks.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'case'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('cases.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['inspection'::text, 'inspection_program'::text, 'inspection_finding'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('inspections.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'form'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('forms.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['meeting'::text, 'meeting_decision'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('meetings.read'::text) AS
    tenant_ids_with)))) AND
    ((source_type <> 'maintenance_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('maintenance.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'dam_usage_right'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dam.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'lims_sample'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('lims.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'tax_code'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tax.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['production_order'::text, 'work_center'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('manufacturing.read'::text) AS
    tenant_ids_with)))) AND ((source_type <> 'bank_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('banking.read'::text) AS tenant_ids_with))))
    AND ((source_type <> 'care_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('care_plans.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'incident'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('incidents.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['advisory'::text, 'advisory_product'::text, 'vulnerability'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('advisories.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'content_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('content.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'document'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('documents.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'customer'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('customers.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'drive_node'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('drive.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'application'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('hiring.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> ALL (ARRAY['purchase_order'::text, 'purchase_requisition'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('inventory.read'::text)
    AS tenant_ids_with)))) AND
    ((source_type <> 'time_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('time_entries.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'pick_list'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warehouse.read'::text) AS tenant_ids_with)))) AND
    ((source_type <> 'payment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('payments.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['message'::text, 'conversation'::text, 'channel'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('messages.read'::text)
    AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['company'::text, 'person'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with))))
    AND ((target_type <> 'deal'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('deals.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'course'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('courses.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'post'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('posts.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'activity'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('activities.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'quote'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('quotes.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['work_item'::text, 'work_project'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tasks.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'employee'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('employees.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'ledger_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('ledger.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'invoice'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('invoices.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['product'::text, 'product_variant'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('catalog.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'rfq'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rfqs.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'till'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tills.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('orders.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'calendar_event'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('calendar.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'booking'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('bookings.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['asset'::text, 'asset_location'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('assets.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'lease'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('leases.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'rental'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'financing_agreement'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('financing.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'subscription'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('subscriptions.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'value_wallet'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('stored_value.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['expense_report'::text, 'expense_line'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('expenses.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'donation_fund'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('donations.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'warranty_claim'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warranty.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'work_order'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dispatch.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'shipment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('shipments.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'contract'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contracts.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['control'::text, 'compliance_policy'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('compliance.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'qualification_type'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('qualifications.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'risk'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('risks.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'case'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('cases.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['inspection'::text, 'inspection_program'::text, 'inspection_finding'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('inspections.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'form'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('forms.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['meeting'::text, 'meeting_decision'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('meetings.read'::text) AS
    tenant_ids_with)))) AND
    ((target_type <> 'maintenance_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('maintenance.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'dam_usage_right'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('dam.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'lims_sample'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('lims.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'tax_code'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tax.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['production_order'::text, 'work_center'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('manufacturing.read'::text) AS
    tenant_ids_with)))) AND ((target_type <> 'bank_account'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('banking.read'::text) AS tenant_ids_with))))
    AND ((target_type <> 'care_plan'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('care_plans.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'incident'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('incidents.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['advisory'::text, 'advisory_product'::text, 'vulnerability'::text])) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('advisories.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'content_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('content.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'document'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('documents.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'customer'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('customers.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'drive_node'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('drive.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'application'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('hiring.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> ALL (ARRAY['purchase_order'::text, 'purchase_requisition'::text])) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('inventory.read'::text)
    AS tenant_ids_with)))) AND
    ((target_type <> 'time_entry'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('time_entries.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'pick_list'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('warehouse.read'::text) AS tenant_ids_with)))) AND
    ((target_type <> 'payment'::text) OR (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('payments.read'::text) AS tenant_ids_with)))))));

REVOKE ALL ON FUNCTION "api"."contract_from_quote"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."contract_from_quote"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."get_document_lines"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."get_document_lines"(uuid, text, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."invoice_from_contract"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."invoice_from_contract"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."invoice_from_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."invoice_from_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."invoice_from_purchase_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."invoice_from_purchase_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."invoice_from_work_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."invoice_from_work_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."link_documents"(uuid, text, text, text, text, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."link_documents"(uuid, text, text, text, text, jsonb, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."time_from_work_order"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."time_from_work_order"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."trace_document"(uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."trace_document"(uuid, text, text, text, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."contract_from_quote"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."contract_from_quote"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."document_neighbors"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."document_neighbors"(uuid, text, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."document_readable"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."document_readable"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."get_document_lines"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."get_document_lines"(uuid, text, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."hidden_document_types"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."invoice_from_contract"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."invoice_from_contract"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."invoice_from_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."invoice_from_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."invoice_from_purchase_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."invoice_from_purchase_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."invoice_from_work_order"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."invoice_from_work_order"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."time_from_work_order"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."time_from_work_order"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."trace_document"(uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."trace_document"(uuid, text, text, text, integer) TO "authenticated", "service_role";
