SET local check_function_bodies = off;

DROP POLICY "bsb_relations_read" ON "better_supabase"."relations";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."relations";

CREATE OR REPLACE FUNCTION better_supabase.link (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  data        jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_kind text;
  v_inverted boolean;
  v_acyclic boolean;
  v_single boolean;
  v_symmetric boolean;
  v_source_type text;
  v_source_id text;
  v_target_type text;
  v_target_id text;
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_id uuid;
  v_created boolean := false;
  v_previous jsonb;
  v_replaced jsonb;
  v_old "better_supabase"."relations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  select k.canonical, k.inverted, k.acyclic, k.single, k.both_ways
    into v_kind, v_inverted, v_acyclic, v_single, v_symmetric
    from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = link.kind;
  if v_kind is null then
    raise exception 'unknown relation kind' using errcode = '22023', hint = 'RELATION_KIND_UNKNOWN';
  end if;
  if v_inverted then
    v_source_type := link.target_type; v_source_id := link.target_id;
    v_target_type := link.source_type; v_target_id := link.source_id;
  else
    v_source_type := link.source_type; v_source_id := link.source_id;
    v_target_type := link.target_type; v_target_id := link.target_id;
  end if;
  if v_symmetric and (v_source_type, v_source_id) > (v_target_type, v_target_id) then
    select v_target_type, v_target_id, v_source_type, v_source_id
      into v_source_type, v_source_id, v_target_type, v_target_id;
  end if;
  if not (v_service or (case when v_kind in ('represents') then coalesce(better_supabase.can('tenant', link.tenant, 'contacts.write'), false) else coalesce(better_supabase.can('tenant', link.tenant, 'relations.manage'), false) end)) then
    raise exception 'not allowed to link records' using errcode = '42501', hint = 'RELATION_FORBIDDEN';
  end if;
  if link.data is not null and jsonb_typeof(link.data) <> 'object' then
    raise exception 'data must be an object' using errcode = '22023', hint = 'RELATION_INVALID';
  end if;
  if link.source_type = link.target_type and link.source_id = link.target_id then
    raise exception 'a record can''t link to itself' using errcode = '22023', hint = 'RELATION_SELF';
  end if;
  if v_kind = 'variant_of' and not (v_source_type in ('drive_node') and v_target_type in ('drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'represents' and not (v_source_type in ('person') and v_target_type in ('customer', 'drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'mitigated_by' and not (v_source_type in ('risk') and v_target_type in ('control', 'work_item', 'drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'materialized_as' and not (v_source_type in ('risk') and v_target_type in ('case')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'affects' and not (v_source_type in ('case')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'assesses' and not (v_source_type in ('inspection') and v_target_type in ('control')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'reported_as' and not (v_source_type in ('vulnerability') and v_target_type in ('incident')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'tracked_as' and not (v_source_type in ('vulnerability', 'advisory') and v_target_type in ('risk')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if not (case link.source_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'stored_value.read'), false))
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'custom_objects.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant and (v_service or (coalesce(better_supabase.can('tenant', link.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (link.source_id)::uuid and s."id" = link.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    else false
  end)
     or not (case link.target_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'stored_value.read'), false))
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'custom_objects.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant and (v_service or (coalesce(better_supabase.can('tenant', link.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (link.target_id)::uuid and s."id" = link.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    else false
  end) then
    raise exception 'not allowed to link these records' using errcode = '42501', hint = 'RELATION_SUBJECT_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_relation_link"(uuid, text, text, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text, $5::text, $6::text)', v_hook::oid::regproc)
        using link.tenant, v_kind, v_source_type, v_source_id, v_target_type, v_target_id;
    end if;
  end;
  if v_acyclic or v_single then
    perform pg_advisory_xact_lock(hashtext(link.tenant::text || ':relation:' || v_kind));
  end if;
  select "id", "data" into v_id, v_previous from "better_supabase"."relations"
    where "tenant_id" = link.tenant and "kind" = v_kind
      and "source_type" = v_source_type and "source_id" = v_source_id
      and "target_type" = v_target_type and "target_id" = v_target_id;
  if v_id is null then
    if v_kind = 'represents' and not coalesce((jsonb_typeof(coalesce(link.data, '{}'::jsonb)) = 'object'
      and (coalesce(link.data, '{}'::jsonb) ->> 'role') in ('legal_representative', 'guardian', 'mentor', 'curator', 'parent', 'contact_person', 'emergency_contact', 'other')
      and (coalesce(link.data, '{}'::jsonb) ->> 'authority') in ('inform', 'act')
      and (coalesce(link.data, '{}'::jsonb) -> 'valid_from' is null or (jsonb_typeof(coalesce(link.data, '{}'::jsonb) -> 'valid_from') = 'string' and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_from', 'date')))
      and (coalesce(link.data, '{}'::jsonb) -> 'valid_until' is null or (jsonb_typeof(coalesce(link.data, '{}'::jsonb) -> 'valid_until') = 'string' and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_until', 'date')))
      and case when pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_from', 'date') and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_until', 'date')
        then (coalesce(link.data, '{}'::jsonb) ->> 'valid_from')::date <= (coalesce(link.data, '{}'::jsonb) ->> 'valid_until')::date else true end), false) then
      raise exception 'this kind of link doesn''t accept this data' using errcode = '22023', hint = 'RELATION_DATA_INVALID';
    end if;
    if v_acyclic and exists (
      with recursive reach(t, i, depth) as (
        select v_target_type, v_target_id, 0
        union
        select r."target_type", r."target_id", reach.depth + 1
        from "better_supabase"."relations" r join reach
          on r."source_type" = reach.t and r."source_id" = reach.i
        where r."tenant_id" = link.tenant and r."kind" = v_kind and reach.depth < 1000
      )
      select 1 from reach where t = v_source_type and i = v_source_id
    ) then
      raise exception 'this link would create a cycle' using errcode = '23514', hint = 'RELATION_CYCLE';
    end if;
    if v_single then
      delete from "better_supabase"."relations"
        where "tenant_id" = link.tenant and "kind" = v_kind
          and "source_type" = v_source_type and "source_id" = v_source_id
        returning * into v_old;
      if v_old."id" is not null then
        v_replaced := jsonb_build_object('targetType', v_old."target_type", 'targetId', v_old."target_id", 'data', v_old."data");
        perform "better_supabase".emit_event('subject.unlinked', jsonb_build_object('organizationId', link.tenant, 'id', v_old."id", 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_old."target_type", 'targetId', v_old."target_id"), 'subjects/' || v_source_type || '/' || v_source_id, (link.tenant)::text, null, 'better-supabase/relations');
      end if;
    end if;
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "data", "created_by")
    values (link.tenant, v_kind, v_source_type, v_source_id, v_target_type, v_target_id, coalesce(link.data, '{}'::jsonb), auth.uid())
    returning "id" into v_id;
    v_created := true;
    perform "better_supabase".emit_event('subject.linked', jsonb_build_object('organizationId', link.tenant, 'id', v_id, 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_target_type, 'targetId', v_target_id), 'subjects/' || v_source_type || '/' || v_source_id, (link.tenant)::text, null, 'better-supabase/relations');
  elsif link.data is not null then
    if v_kind = 'represents' and not coalesce((jsonb_typeof(link.data) = 'object'
      and (link.data ->> 'role') in ('legal_representative', 'guardian', 'mentor', 'curator', 'parent', 'contact_person', 'emergency_contact', 'other')
      and (link.data ->> 'authority') in ('inform', 'act')
      and (link.data -> 'valid_from' is null or (jsonb_typeof(link.data -> 'valid_from') = 'string' and pg_input_is_valid(link.data ->> 'valid_from', 'date')))
      and (link.data -> 'valid_until' is null or (jsonb_typeof(link.data -> 'valid_until') = 'string' and pg_input_is_valid(link.data ->> 'valid_until', 'date')))
      and case when pg_input_is_valid(link.data ->> 'valid_from', 'date') and pg_input_is_valid(link.data ->> 'valid_until', 'date')
        then (link.data ->> 'valid_from')::date <= (link.data ->> 'valid_until')::date else true end), false) then
      raise exception 'this kind of link doesn''t accept this data' using errcode = '22023', hint = 'RELATION_DATA_INVALID';
    end if;
    update "better_supabase"."relations" set "data" = link.data where "id" = v_id;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_relation_link"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return jsonb_build_object(
    'id', v_id, 'kind', v_kind, 'created', v_created,
    'sourceType', v_source_type, 'sourceId', v_source_id,
    'targetType', v_target_type, 'targetId', v_target_id,
    'previousData', case when v_created then null else v_previous end,
    'replaced', v_replaced);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.unlink (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_kind text;
  v_inverted boolean;
  v_acyclic boolean;
  v_single boolean;
  v_symmetric boolean;
  v_source_type text;
  v_source_id text;
  v_target_type text;
  v_target_id text;
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_old "better_supabase"."relations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  select k.canonical, k.inverted, k.acyclic, k.single, k.both_ways
    into v_kind, v_inverted, v_acyclic, v_single, v_symmetric
    from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = unlink.kind;
  if v_kind is null then
    raise exception 'unknown relation kind' using errcode = '22023', hint = 'RELATION_KIND_UNKNOWN';
  end if;
  if v_inverted then
    v_source_type := unlink.target_type; v_source_id := unlink.target_id;
    v_target_type := unlink.source_type; v_target_id := unlink.source_id;
  else
    v_source_type := unlink.source_type; v_source_id := unlink.source_id;
    v_target_type := unlink.target_type; v_target_id := unlink.target_id;
  end if;
  if v_symmetric and (v_source_type, v_source_id) > (v_target_type, v_target_id) then
    select v_target_type, v_target_id, v_source_type, v_source_id
      into v_source_type, v_source_id, v_target_type, v_target_id;
  end if;
  if not (v_service or (case when v_kind in ('represents') then coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.write'), false) else coalesce(better_supabase.can('tenant', unlink.tenant, 'relations.manage'), false) end)) then
    raise exception 'not allowed to unlink records' using errcode = '42501', hint = 'RELATION_FORBIDDEN';
  end if;
  if not (case unlink.source_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'stored_value.read'), false))
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'custom_objects.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant and (v_service or (coalesce(better_supabase.can('tenant', unlink.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (unlink.source_id)::uuid and s."id" = unlink.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    else false
  end)
     or not (case unlink.target_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'stored_value.read'), false))
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'custom_objects.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant and (v_service or (coalesce(better_supabase.can('tenant', unlink.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (unlink.target_id)::uuid and s."id" = unlink.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    else false
  end) then
    raise exception 'not allowed to unlink these records' using errcode = '42501', hint = 'RELATION_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."relations"
    where "tenant_id" = unlink.tenant and "kind" = v_kind
      and "source_type" = v_source_type and "source_id" = v_source_id
      and "target_type" = v_target_type and "target_id" = v_target_id
    returning * into v_old;
  if v_old."id" is null then
    return jsonb_build_object('removed', false, 'data', null);
  end if;
  perform "better_supabase".emit_event('subject.unlinked', jsonb_build_object('organizationId', unlink.tenant, 'id', v_old."id", 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_target_type, 'targetId', v_target_id), 'subjects/' || v_source_type || '/' || v_source_id, (unlink.tenant)::text, null, 'better-supabase/relations');
  return jsonb_build_object('removed', true, 'data', v_old."data");
end;
$function$;

CREATE POLICY "bsb_relations_read" ON "better_supabase"."relations"
  FOR SELECT
  TO "authenticated"
  USING
    ((((kind <> 'represents'::text) AND (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('relations.read'::text) AS tenant_ids_with)))) OR ((kind =
    'represents'::text) AND (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with))))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."relations"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('relations.read'::text) AS tenant_ids_with))) OR
    (tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('contacts.read'::text) AS tenant_ids_with)))));
