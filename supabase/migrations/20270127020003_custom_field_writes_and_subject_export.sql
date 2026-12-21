SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.delete_field_value (
  value_id uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or (case when v_type in ('drive_node') then case v_type
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_subject)::uuid and s."tenant_id" = v_tenant and (coalesce(better_supabase.can('tenant', v_tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    else false
  end else coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false) end)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case v_type
    when 'message' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'channel' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'company' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'person' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'deal' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'course' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'post' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'activity' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'quote' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_item' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_project' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'employee' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'ledger_account' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'invoice' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'product' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'product_variant' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'rfq' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'till' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'calendar_event' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'booking' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'asset' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'asset_location' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'lease' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'rental' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'financing_agreement' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'subscription' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'value_wallet' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'custom_object_record' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'expense_report' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'expense_line' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'donation_fund' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'warranty_claim' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'shipment' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'contract' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'control' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'compliance_policy' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'qualification_type' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'risk' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'case' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection_program' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection_finding' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'form' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'meeting' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'meeting_decision' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'maintenance_plan' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'dam_usage_right' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'lims_sample' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'tax_code' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'production_order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_center' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'bank_account' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'care_plan' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'incident' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'advisory' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'advisory_product' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'vulnerability' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'content_entry' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'document' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'customer' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'drive_node' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'fields'), false)
    when 'application' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'contact' then coalesce(better_supabase.can('tenant', v_tenant, 'contacts.write'), false)
    when 'organization' then coalesce(better_supabase.can('tenant', v_tenant, 'organization.update'), false)
    when 'task' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'change_request' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    else false
  end) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  perform "better_supabase".emit_event('field_value.deleted', jsonb_build_object('organizationId', v_tenant, 'id', delete_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || delete_field_value.value_id::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return true;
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
    when 'custom_object_record' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."custom_object_records" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.custom_object_records';
      v_reveal := 'custom_object_records_reveal';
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
  if v_record is null or not (((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) and (case request_subject_export.subject_type
      when 'channel' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'company' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'person' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'deal' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'course' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'post' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'activity' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'quote' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_item' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_project' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'employee' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'ledger_account' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'invoice' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'product' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'product_variant' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'rfq' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'till' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'calendar_event' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'booking' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'asset' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'asset_location' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'lease' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'rental' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'financing_agreement' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'subscription' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'value_wallet' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'custom_object_record' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'expense_report' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'expense_line' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'donation_fund' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'warranty_claim' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'shipment' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'contract' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'control' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'compliance_policy' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'qualification_type' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'risk' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'case' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection_program' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection_finding' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'form' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'meeting' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'meeting_decision' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'maintenance_plan' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'dam_usage_right' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'lims_sample' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'tax_code' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'production_order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_center' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'bank_account' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'care_plan' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'incident' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'advisory' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'advisory_product' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'vulnerability' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'content_entry' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'document' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'customer' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'drive_node' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'application' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'message' then exists (select 1 from "better_supabase"."messages" m where m."id" = (request_subject_export.subject_id)::uuid and coalesce("better_supabase"."can_conversation"(m."conversation_id", 'read'), false))
      when 'conversation' then coalesce("better_supabase"."can_conversation"((request_subject_export.subject_id)::uuid, 'read'), false)
      else true
    end)) then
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
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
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
  from "better_supabase"."work_item_blockers" t where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and (v_tenant is null or t."tenant_id"::text = v_tenant::text);
  if jsonb_array_length(v_rows) > 0 then
    v_parts := v_parts || jsonb_build_object('better_supabase.work_item_blockers', v_rows);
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

CREATE OR REPLACE FUNCTION better_supabase.set_field_value (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid,
  value        text,
  legal_entity uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case set_field_value.subject_type
    when 'message' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'channel' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'company' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'person' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'deal' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'course' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'post' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'activity' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'quote' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'work_item' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'work_project' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'employee' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'ledger_account' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'invoice' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'product' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'product_variant' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'rfq' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'till' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'order' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'calendar_event' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'booking' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'asset' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'asset_location' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'lease' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'rental' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'financing_agreement' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'subscription' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'value_wallet' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'custom_object_record' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'expense_report' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'expense_line' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'donation_fund' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'warranty_claim' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'work_order' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'shipment' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'contract' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'control' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'compliance_policy' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'qualification_type' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'risk' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'case' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'inspection' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'inspection_program' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'inspection_finding' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'form' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'meeting' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'meeting_decision' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'maintenance_plan' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'dam_usage_right' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'lims_sample' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'tax_code' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'production_order' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'work_center' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'bank_account' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'care_plan' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'incident' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'advisory' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'advisory_product' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'vulnerability' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'content_entry' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'document' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'customer' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'drive_node' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'fields'), false)
    when 'application' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'contact' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'contacts.write'), false)
    when 'organization' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'organization.update'), false)
    when 'task' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    when 'change_request' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    else false
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not ((d."scope_type" is null or case set_field_value.subject_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (set_field_value.subject_id)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end))) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text", legal_entity_id)
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || set_field_value.tenant::text, set_field_value.value) else set_field_value.value end, set_field_value.legal_entity)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id", (coalesce(legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid)))
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', set_field_value.tenant, 'id', v_id, 'subjectType', set_field_value.subject_type, 'subjectId', set_field_value.subject_id), 'field-values/' || v_id::text, (set_field_value.tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', v_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.update_field_value (
  value_id uuid,
  value    text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or (case when v_type in ('drive_node') then case v_type
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_subject)::uuid and s."tenant_id" = v_tenant and (coalesce(better_supabase.can('tenant', v_tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    else false
  end else coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false) end)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case v_type
    when 'message' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'channel' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'company' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'person' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'deal' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'course' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'post' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'activity' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'quote' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_item' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_project' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'employee' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'ledger_account' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'invoice' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'product' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'product_variant' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'rfq' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'till' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'calendar_event' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'booking' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'asset' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'asset_location' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'lease' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'rental' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'financing_agreement' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'subscription' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'value_wallet' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'custom_object_record' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'expense_report' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'expense_line' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'donation_fund' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'warranty_claim' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'shipment' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'contract' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'control' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'compliance_policy' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'qualification_type' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'risk' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'case' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection_program' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'inspection_finding' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'form' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'meeting' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'meeting_decision' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'maintenance_plan' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'dam_usage_right' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'lims_sample' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'tax_code' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'production_order' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'work_center' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'bank_account' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'care_plan' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'incident' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'advisory' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'advisory_product' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'vulnerability' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'content_entry' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'document' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'customer' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'drive_node' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'fields'), false)
    when 'application' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'contact' then coalesce(better_supabase.can('tenant', v_tenant, 'contacts.write'), false)
    when 'organization' then coalesce(better_supabase.can('tenant', v_tenant, 'organization.update'), false)
    when 'task' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'change_request' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    else false
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not ((d."scope_type" is null or case v_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_subject)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end))) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, update_field_value.value) else update_field_value.value end
  where "id" = update_field_value.value_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', update_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || update_field_value.value_id::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', update_field_value.value_id);
end;
$function$;
