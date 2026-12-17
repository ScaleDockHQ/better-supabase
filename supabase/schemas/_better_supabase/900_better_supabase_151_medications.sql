-- better-supabase module: medications
-- @bsb-block medications@1 managed
-- @bsb-hash sha256:afba1289554f36ad95f332d2376ee7e2993e45daaad5a35c3546b0846e0f8318
-- A medication catalog per organization, orders for a record with a dose, route, schedule and an as-needed maximum, orders imported from a pharmacy, planned doses, each dose recorded as given, refused, skipped or missed with a second check for high-risk medication, and a medication chart per record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Medications: the organization's catalog, orders for a record with a dose,
-- route and schedule, planned doses, and each dose given, refused, skipped or
-- missed, with a second check for high-risk medication.

create table "better_supabase"."medications" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_medications_name_check check (length("name") >= 1 and length("name") <= 300),
  -- The catalog the code is from; custom is the organization's own entry.
  "code_system" text not null default 'custom' constraint bsb_medications_code_system_check check ("code_system" in ('gtin', 'hpk', 'atc', 'rxnorm', 'custom')),
  "code" text constraint bsb_medications_code_check check ("code" is null or length("code") >= 1 and length("code") <= 100),
  "form" text constraint bsb_medications_form_check check ("form" is null or length("form") <= 100),
  "strength" text constraint bsb_medications_strength_check check ("strength" is null or length("strength") <= 100),
  "unit" text not null constraint bsb_medications_unit_check check (length("unit") >= 1 and length("unit") <= 50),
  -- A dose of a high-risk medication needs a second member to check it.
  "high_risk" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "medications_tenant_idx" on "better_supabase"."medications" ("tenant_id", "name");
create unique index "medications_code_idx" on "better_supabase"."medications" ("tenant_id", "code_system", "code") where "code" is not null;
alter table "better_supabase"."medications" enable row level security;
revoke all on "better_supabase"."medications" from public, anon, authenticated;
grant select on "better_supabase"."medications" to authenticated;
grant all on "better_supabase"."medications" to service_role;

create table "better_supabase"."medication_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The record the order is for, a type in config.recordTypes.
  "subject_type" text not null,
  "subject_id" text not null,
  "medication_id" uuid not null,
  "dose" numeric not null constraint bsb_medication_orders_dose_check check ("dose" > 0),
  "dose_unit" text not null constraint bsb_medication_orders_dose_unit_check check (length("dose_unit") >= 1 and length("dose_unit") <= 50),
  "route" text constraint bsb_medication_orders_route_check check ("route" is null or length("route") <= 100),
  -- {times: ["08:00"]} or {everyHours: 8, startTime: "06:00"}, with optional
  -- ISO weekdays; null for an order given only as needed.
  "schedule" jsonb,
  "as_needed" boolean not null default false,
  "as_needed_reason" text constraint bsb_medication_orders_as_needed_reason_check check ("as_needed_reason" is null or length("as_needed_reason") <= 500),
  -- The most of the dose unit given in any 24 hours, for an as-needed order.
  "max_per_day" numeric constraint bsb_medication_orders_max_per_day_check check ("max_per_day" is null or "max_per_day" > 0),
  "starts_on" date not null,
  "ends_on" date,
  "prescriber" text constraint bsb_medication_orders_prescriber_check check ("prescriber" is null or length("prescriber") <= 300),
  "source" text not null default 'prescriber' constraint bsb_medication_orders_source_check check ("source" in ('prescriber', 'pharmacy', 'import')),
  -- The order's id in the pharmacy or prescribing system it was imported from.
  "external_id" text constraint bsb_medication_orders_external_id_check check ("external_id" is null or length("external_id") <= 200),
  "requires_double_check" boolean not null default false,
  "status" text not null default 'active' constraint bsb_medication_orders_status_check check ("status" in ('active', 'paused', 'stopped')),
  "stopped_reason" text constraint bsb_medication_orders_stopped_reason_check check ("stopped_reason" is null or length("stopped_reason") <= 1000),
  "signature_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_medication_orders_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  constraint bsb_medication_orders_check1 check ("as_needed" or "schedule" is not null),
  unique ("tenant_id", "id"),
  foreign key ("tenant_id", "medication_id") references "better_supabase"."medications" ("tenant_id", "id") on delete no action
);
create index "medication_orders_item_idx" on "better_supabase"."medication_orders" ("tenant_id", "medication_id");
create index "medication_orders_subject_idx" on "better_supabase"."medication_orders" ("subject_type", "subject_id");
create index "medication_orders_status_idx" on "better_supabase"."medication_orders" ("tenant_id", "status");
create unique index "medication_orders_external_idx" on "better_supabase"."medication_orders" ("tenant_id", "external_id") where "external_id" is not null;
alter table "better_supabase"."medication_orders" enable row level security;
revoke all on "better_supabase"."medication_orders" from public, anon, authenticated;
grant select on "better_supabase"."medication_orders" to authenticated;
grant all on "better_supabase"."medication_orders" to service_role;
-- Whether the caller may read the subject a row of medications names, apart from
-- the permission of the types in the gate (ADR 1232): the subject row has to be
-- visible to them (its own policies apply), with the record grants and team
-- check of the types that have them. plpgsql, so a statement plans only the
-- branch of the type it reads and a table a later module creates binds late.
create or replace function "better_supabase"."medications_subject_readable"(subject_type text, subject_id text, tenant uuid)
returns boolean
language plpgsql
stable
security invoker
cost 1000
set search_path = ''
as $$
begin
  case medications_subject_readable.subject_type
    when 'message' then return coalesce(exists (select 1 from "better_supabase"."messages" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'conversation' then return coalesce(exists (select 1 from "better_supabase"."conversations" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'channel' then return coalesce(exists (select 1 from "better_supabase"."channels" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'company' then return coalesce(exists (select 1 from "better_supabase"."companies" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'person' then return coalesce(exists (select 1 from "better_supabase"."people" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'deal' then return coalesce(exists (select 1 from "better_supabase"."deals" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'course' then return coalesce(exists (select 1 from "better_supabase"."courses" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'post' then return coalesce(exists (select 1 from "better_supabase"."posts" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'activity' then return coalesce(exists (select 1 from "better_supabase"."activities" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'quote' then return coalesce(exists (select 1 from "better_supabase"."quotes" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'work_item' then return coalesce(exists (select 1 from "better_supabase"."work_items" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'work_project' then return coalesce(exists (select 1 from "better_supabase"."work_projects" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'employee' then return coalesce(exists (select 1 from "better_supabase"."employees" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'ledger_account' then return coalesce(exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'invoice' then return coalesce(exists (select 1 from "better_supabase"."invoices" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'product' then return coalesce(exists (select 1 from "better_supabase"."products" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'product_variant' then return coalesce(exists (select 1 from "better_supabase"."product_variants" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'order' then return coalesce(exists (select 1 from "better_supabase"."orders" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'calendar_event' then return coalesce(exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'booking' then return coalesce(exists (select 1 from "better_supabase"."bookings" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'asset' then return coalesce(exists (select 1 from "better_supabase"."assets" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'asset_location' then return coalesce(exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'lease' then return coalesce(exists (select 1 from "better_supabase"."leases" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'expense_report' then return coalesce(exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'expense_line' then return coalesce(exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'donation_fund' then return coalesce(exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'work_order' then return coalesce(exists (select 1 from "better_supabase"."work_orders" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'shipment' then return coalesce(exists (select 1 from "better_supabase"."shipments" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'contract' then return coalesce(exists (select 1 from "better_supabase"."contracts" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'control' then return coalesce(exists (select 1 from "better_supabase"."controls" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'compliance_policy' then return coalesce(exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'qualification_type' then return coalesce(exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'risk' then return coalesce(exists (select 1 from "better_supabase"."risks" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'case' then return coalesce(exists (select 1 from "better_supabase"."cases" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'form' then return coalesce(exists (select 1 from "better_supabase"."forms" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'tax_code' then return coalesce(exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'incident' then return coalesce(exists (select 1 from "better_supabase"."incidents" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'content_entry' then return coalesce(exists (select 1 from "better_supabase"."content_entries" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'document' then return coalesce(exists (select 1 from "better_supabase"."documents" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'customer' then return coalesce(exists (select 1 from "public"."customers" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."organization_id" = medications_subject_readable.tenant) and (medications_subject_readable.tenant = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', medications_subject_readable.subject_id)), false);
    when 'drive_node' then return coalesce(exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant and ((medications_subject_readable.tenant = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', medications_subject_readable.subject_id))), false);
    when 'organization' then return coalesce(exists (select 1 from "public"."organizations" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."id" = medications_subject_readable.tenant), false);
    when 'application' then return coalesce(exists (select 1 from "better_supabase"."applications" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."tenant_id" = medications_subject_readable.tenant), false);
    when 'change_request' then return coalesce(exists (select 1 from "public"."change_requests" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."organization_id" = medications_subject_readable.tenant), false);
    when 'project' then return coalesce(exists (select 1 from "public"."projects" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."organization_id" = medications_subject_readable.tenant), false);
    when 'task' then return coalesce(exists (select 1 from "public"."tasks" s where s."id" = (medications_subject_readable.subject_id)::uuid and s."organization_id" = medications_subject_readable.tenant), false);
    else return coalesce(coalesce("better_supabase"."can_subject"(medications_subject_readable.subject_type, medications_subject_readable.subject_id, 'read'), false), false);
  end case;
end;
$$;
revoke execute on function "better_supabase"."medications_subject_readable"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."medications_subject_readable"(text, text, uuid) to authenticated, service_role;
create policy bsb_medication_orders_read on "better_supabase"."medication_orders"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read'))) and case "better_supabase"."medication_orders"."subject_type"
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id") and ("better_supabase"."medication_orders"."tenant_id" = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', "better_supabase"."medication_orders"."subject_id"))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."tenant_id" = "better_supabase"."medication_orders"."tenant_id" and (("better_supabase"."medication_orders"."tenant_id" = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', "better_supabase"."medication_orders"."subject_id")))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."id" = "better_supabase"."medication_orders"."tenant_id")
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    else (coalesce("better_supabase"."medication_orders"."subject_type" = any(array['message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'expense_report', 'expense_line', 'donation_fund', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'form', 'tax_code', 'incident', 'content_entry', 'document', 'application']), false) = false or ("better_supabase"."medication_orders"."tenant_id", "better_supabase"."medication_orders"."subject_type") in (select t.tenant, g.type from better_supabase.tenant_ids_with('messages.read') as t(tenant) cross join unnest(array['message', 'conversation', 'channel']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('contacts.read') as t(tenant) cross join unnest(array['company', 'person']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('deals.read') as t(tenant) cross join unnest(array['deal']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('courses.read') as t(tenant) cross join unnest(array['course']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('posts.read') as t(tenant) cross join unnest(array['post']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('activities.read') as t(tenant) cross join unnest(array['activity']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('quotes.read') as t(tenant) cross join unnest(array['quote']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tasks.read') as t(tenant) cross join unnest(array['work_item', 'work_project']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('employees.read') as t(tenant) cross join unnest(array['employee']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('ledger.read') as t(tenant) cross join unnest(array['ledger_account']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('invoices.read') as t(tenant) cross join unnest(array['invoice']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('catalog.read') as t(tenant) cross join unnest(array['product', 'product_variant']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('orders.read') as t(tenant) cross join unnest(array['order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('calendar.read') as t(tenant) cross join unnest(array['calendar_event']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('bookings.read') as t(tenant) cross join unnest(array['booking']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('assets.read') as t(tenant) cross join unnest(array['asset', 'asset_location']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('leases.read') as t(tenant) cross join unnest(array['lease']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('expenses.read') as t(tenant) cross join unnest(array['expense_report', 'expense_line']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('donations.read') as t(tenant) cross join unnest(array['donation_fund']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('dispatch.read') as t(tenant) cross join unnest(array['work_order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('shipments.read') as t(tenant) cross join unnest(array['shipment']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('contracts.read') as t(tenant) cross join unnest(array['contract']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('compliance.read') as t(tenant) cross join unnest(array['control', 'compliance_policy']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('qualifications.read') as t(tenant) cross join unnest(array['qualification_type']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('risks.read') as t(tenant) cross join unnest(array['risk']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('cases.read') as t(tenant) cross join unnest(array['case']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('forms.read') as t(tenant) cross join unnest(array['form']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tax.read') as t(tenant) cross join unnest(array['tax_code']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('incidents.read') as t(tenant) cross join unnest(array['incident']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('content.read') as t(tenant) cross join unnest(array['content_entry']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('documents.read') as t(tenant) cross join unnest(array['document']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('hiring.read') as t(tenant) cross join unnest(array['application']) as g(type))) and "better_supabase"."medications_subject_readable"("better_supabase"."medication_orders"."subject_type", "better_supabase"."medication_orders"."subject_id", "better_supabase"."medication_orders"."tenant_id")
  end) or (("tenant_id")::text, ("subject_type")::text, ("subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g));
create policy bsb_medications_read on "better_supabase"."medications"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read')))) or exists (select 1 from "better_supabase"."medication_orders" x where x."tenant_id" = "better_supabase"."medications"."tenant_id" and x."medication_id" = "better_supabase"."medications"."id" and (("tenant_id")::text, (x."subject_type")::text, (x."subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)));

create table "better_supabase"."medication_administrations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "order_id" uuid not null,
  -- The planned time; null for an as-needed dose.
  "scheduled_at" timestamptz,
  "administered_at" timestamptz,
  "status" text not null default 'planned' constraint bsb_medication_administrations_status_check check ("status" in ('planned', 'given', 'refused', 'skipped', 'missed')),
  "dose" numeric constraint bsb_medication_administrations_dose_check check ("dose" is null or "dose" > 0),
  "performer_id" uuid,
  -- The second member who checked a high-risk dose.
  "checked_by" uuid,
  "reason" text constraint bsb_medication_administrations_reason_check check ("reason" is null or length("reason") <= 1000),
  "note" text constraint bsb_medication_administrations_note_check check ("note" is null or length("note") <= 2000),
  "signature_id" uuid,
  constraint bsb_medication_administrations_check check ("checked_by" is null or "checked_by" is distinct from "performer_id"),
  unique ("order_id", "scheduled_at"),
  foreign key ("tenant_id", "order_id") references "better_supabase"."medication_orders" ("tenant_id", "id") on delete cascade
);
create index "medication_administrations_order_idx" on "better_supabase"."medication_administrations" ("tenant_id", "order_id");
create index "medication_administrations_planned_idx" on "better_supabase"."medication_administrations" ("scheduled_at") where "status" = 'planned';
create index "medication_administrations_given_idx" on "better_supabase"."medication_administrations" ("order_id", "administered_at") where "status" = 'given';
alter table "better_supabase"."medication_administrations" enable row level security;
revoke all on "better_supabase"."medication_administrations" from public, anon, authenticated;
grant select on "better_supabase"."medication_administrations" to authenticated;
grant all on "better_supabase"."medication_administrations" to service_role;
create policy bsb_medication_administrations_read on "better_supabase"."medication_administrations"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read'))) and exists (select 1 from "better_supabase"."medication_orders" x where x."id" = "order_id" and coalesce("better_supabase"."can_subject"(x."subject_type", x."subject_id", 'read'), false))) or exists (select 1 from "better_supabase"."medication_orders" x where x."id" = "order_id" and ((x."tenant_id")::text, (x."subject_type")::text, (x."subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)));

-- Adds a medication to the organization's catalog, or changes one
-- (medication_id). A code from a catalog other than custom is unique in the
-- organization.

create or replace function "better_supabase"."upsert_medication"(tenant uuid, name text, unit text, code_system text default 'custom', code text default null, form text default null, strength text default null, high_risk boolean default false, medication_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_medication "better_supabase"."medications"%rowtype;
  v_name text;
  v_med_unit text;
  v_system text;
  v_code text;
  v_form text;
  v_strength text;
  v_high_risk boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_medication.tenant, 'medications.prescribe'), false)) then
    raise exception 'not allowed to change the medication catalog' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  v_name := nullif(trim(upsert_medication.name), '');
  v_med_unit := nullif(trim(upsert_medication.unit), '');
  v_system := coalesce(nullif(trim(upsert_medication.code_system), ''), 'custom');
  v_code := nullif(trim(upsert_medication.code), '');
  v_form := nullif(trim(upsert_medication.form), '');
  v_strength := nullif(trim(upsert_medication.strength), '');
  v_high_risk := coalesce(upsert_medication.high_risk, false);
  if v_name is null or length(v_name) > 300 then
    raise exception 'a medication needs a name of at most 300 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_med_unit is null or length(v_med_unit) > 50 then
    raise exception 'a medication needs a unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system is null or v_system not in ('gtin', 'hpk', 'atc', 'rxnorm', 'custom') then
    raise exception 'code_system is gtin, hpk, atc, rxnorm or custom' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_code is not null and length(v_code) > 100 then
    raise exception 'a code is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system <> 'custom' and v_code is null then
    raise exception 'a medication from a catalog needs its code' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if coalesce(length(v_form), 0) > 100 or coalesce(length(v_strength), 0) > 100 then
    raise exception 'form and strength are at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."medications" x
    where x."tenant_id" = upsert_medication.tenant and x."code_system" = v_system and x."code" = v_code
      and x."id" is distinct from upsert_medication.medication_id
  ) then
    raise exception 'the catalog already has a medication with this code' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if upsert_medication.medication_id is null then
    insert into "better_supabase"."medications" ("tenant_id", "name", "code_system", "code", "form", "strength", "unit", "high_risk")
    values (upsert_medication.tenant, v_name, v_system, v_code, v_form, v_strength, v_med_unit, v_high_risk)
    returning * into v_medication;
  else
    update "better_supabase"."medications" x set
    "name" = v_name,
    "code_system" = v_system,
    "code" = v_code,
    "form" = v_form,
    "strength" = v_strength,
    "unit" = v_med_unit,
    "high_risk" = v_high_risk,
    "archived_at" = null,
    "updated_at" = now()
    where x."id" = upsert_medication.medication_id and x."tenant_id" = upsert_medication.tenant
    returning x.* into v_medication;
    if not found then
      raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_medication"(uuid, text, text, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_medication"(uuid, text, text, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Archives a medication: new orders can't use it; its orders stay.
create or replace function "better_supabase"."archive_medication"(medication_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_medication "better_supabase"."medications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_medication from "better_supabase"."medications" x where x."id" = archive_medication.medication_id;
  if not found then
    raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_medication."tenant_id", 'medications.read'), false)) then
    raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_medication."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to change the medication catalog' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_medication."archived_at" is not null then
    return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
  end if;
  update "better_supabase"."medications" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_medication."id"
  returning x.* into v_medication;
  perform "better_supabase".emit_event('medication.archived', jsonb_build_object('organizationId', v_medication."tenant_id", 'medicationId', v_medication."id", 'name', v_medication."name"), 'medications/' || v_medication."id"::text, (v_medication."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication.archived',
    category => 'data',
    target_type => 'medication',
    record_id => v_medication."id"::text,
    summary => 'Medication archived',
    tenant => (v_medication."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_medication."tenant_id", 'medicationId', v_medication."id", 'name', v_medication."name")
  );
  return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_medication"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_medication"(uuid) to authenticated, service_role;

-- Restores an archived medication: new orders can use it again.
create or replace function "better_supabase"."restore_medication"(medication_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_medication "better_supabase"."medications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_medication from "better_supabase"."medications" x where x."id" = restore_medication.medication_id;
  if not found then
    raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_medication."tenant_id", 'medications.read'), false)) then
    raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_medication."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to change the medication catalog' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_medication."archived_at" is null then
    return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
  end if;
  update "better_supabase"."medications" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_medication."id"
  returning x.* into v_medication;
  perform "better_supabase".emit_event('medication.restored', jsonb_build_object('organizationId', v_medication."tenant_id", 'medicationId', v_medication."id", 'name', v_medication."name"), 'medications/' || v_medication."id"::text, (v_medication."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication.restored',
    category => 'data',
    target_type => 'medication',
    record_id => v_medication."id"::text,
    summary => 'Medication restored',
    tenant => (v_medication."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_medication."tenant_id", 'medicationId', v_medication."id", 'name', v_medication."name")
  );
  return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_medication"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_medication"(uuid) to authenticated, service_role;

-- Stores an item picked from a MedicationCatalog (name, unit, codeSystem,
-- code, form, strength, highRisk) in the organization's catalog. An item
-- already there under its code is updated, so picking it twice is safe.
create or replace function "better_supabase"."import_medication"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_medication "better_supabase"."medications"%rowtype;
  v_name text;
  v_med_unit text;
  v_system text;
  v_code text;
  v_form text;
  v_strength text;
  v_high_risk boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_medication.tenant, 'medications.prescribe'), false)) then
    raise exception 'not allowed to change the medication catalog' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if import_medication.item is null or jsonb_typeof(import_medication.item) <> 'object' then
    raise exception 'a catalog item is an object' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  v_name := nullif(trim(import_medication.item ->> 'name'), '');
  v_med_unit := nullif(trim(import_medication.item ->> 'unit'), '');
  v_system := coalesce(nullif(trim(import_medication.item ->> 'codeSystem'), ''), 'custom');
  v_code := nullif(trim(import_medication.item ->> 'code'), '');
  v_form := nullif(trim(import_medication.item ->> 'form'), '');
  v_strength := nullif(trim(import_medication.item ->> 'strength'), '');
  v_high_risk := coalesce((import_medication.item ->> 'highRisk')::boolean, false);
  if v_name is null or length(v_name) > 300 then
    raise exception 'a medication needs a name of at most 300 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_med_unit is null or length(v_med_unit) > 50 then
    raise exception 'a medication needs a unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system is null or v_system not in ('gtin', 'hpk', 'atc', 'rxnorm', 'custom') then
    raise exception 'code_system is gtin, hpk, atc, rxnorm or custom' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_code is not null and length(v_code) > 100 then
    raise exception 'a code is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system <> 'custom' and v_code is null then
    raise exception 'a medication from a catalog needs its code' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if coalesce(length(v_form), 0) > 100 or coalesce(length(v_strength), 0) > 100 then
    raise exception 'form and strength are at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  select * into v_medication from "better_supabase"."medications" x
  where x."tenant_id" = import_medication.tenant and x."code_system" = v_system and x."code" = v_code
  for update;
  if found then
    update "better_supabase"."medications" x set
    "name" = v_name,
    "code_system" = v_system,
    "code" = v_code,
    "form" = v_form,
    "strength" = v_strength,
    "unit" = v_med_unit,
    "high_risk" = v_high_risk,
    "updated_at" = now()
    where x."id" = v_medication."id"
    returning x.* into v_medication;
  else
    insert into "better_supabase"."medications" ("tenant_id", "name", "code_system", "code", "form", "strength", "unit", "high_risk")
    values (import_medication.tenant, v_name, v_system, v_code, v_form, v_strength, v_med_unit, v_high_risk)
    returning * into v_medication;
  end if;
  return jsonb_build_object('id', v_medication."id", 'organizationId', v_medication."tenant_id", 'name', v_medication."name", 'codeSystem', v_medication."code_system", 'code', v_medication."code", 'form', v_medication."form", 'strength', v_medication."strength", 'unit', v_medication."unit", 'highRisk', v_medication."high_risk", 'archivedAt', v_medication."archived_at", 'createdAt', v_medication."created_at", 'updatedAt', v_medication."updated_at");
end;
$$;
revoke execute on function "better_supabase"."import_medication"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_medication"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_medications"(tenant uuid, search text default null, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'codeSystem', x."code_system", 'code', x."code", 'form', x."form", 'strength', x."strength", 'unit', x."unit", 'highRisk', x."high_risk", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."id"), '[]'::jsonb)
  from "better_supabase"."medications" x
  where x."tenant_id" = list_medications.tenant
    and (coalesce(list_medications.include_archived, false) or x."archived_at" is null)
    and (nullif(trim(list_medications.search), '') is null
      or x."name" ilike '%' || trim(list_medications.search) || '%'
      or x."code" = trim(list_medications.search))
$$;
revoke execute on function "better_supabase"."list_medications"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_medications"(uuid, text, boolean) to authenticated, service_role;

-- Prescribes a medication for a record. attrs holds dose, doseUnit (the
-- medication's unit by default), route, schedule, asNeeded, asNeededReason,
-- maxPerDay, startsOn (today by default), endsOn, prescriber,
-- requiresDoubleCheck and fields, the extra columns by name.
create or replace function "better_supabase"."prescribe_medication"(tenant uuid, subject_type text, subject_id text, medication_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
  v_medication "better_supabase"."medications"%rowtype;
  v_attrs jsonb := coalesce(prescribe_medication.attrs, '{}'::jsonb);
  v_dose numeric;
  v_unit text;
  v_route text;
  v_schedule jsonb;
  v_as_needed boolean;
  v_as_needed_reason text;
  v_max numeric;
  v_starts date;
  v_ends date;
  v_prescriber text;
  v_double boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', prescribe_medication.tenant, 'medications.prescribe'), false)) then
    raise exception 'not allowed to prescribe medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if not (case prescribe_medication.subject_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (prescribe_medication.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (prescribe_medication.subject_id)::uuid and s."id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (prescribe_medication.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (prescribe_medication.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (prescribe_medication.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (prescribe_medication.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(prescribe_medication.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(prescribe_medication.subject_type, prescribe_medication.subject_id, 'read')) then
    raise exception 'the record isn''t in this organization' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  select * into v_medication from "better_supabase"."medications" x
  where x."id" = prescribe_medication.medication_id and x."tenant_id" = prescribe_medication.tenant and x."archived_at" is null;
  if not found then
    raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
  end if;
  if jsonb_typeof(v_attrs) <> 'object' then
    raise exception 'attrs is an object' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  v_dose := case when v_attrs ? 'dose' then ((v_attrs -> 'dose') #>> '{}')::numeric else null end;
  v_unit := case when v_attrs ? 'doseUnit' then nullif(trim((v_attrs -> 'doseUnit') #>> '{}'), '') else v_medication."unit" end;
  v_route := case when v_attrs ? 'route' then nullif(trim((v_attrs -> 'route') #>> '{}'), '') else null end;
  v_schedule := case when v_attrs ? 'schedule' then nullif((v_attrs -> 'schedule'), 'null'::jsonb) else null end;
  v_as_needed := coalesce(case when v_attrs ? 'asNeeded' then ((v_attrs -> 'asNeeded') #>> '{}')::boolean else null end, false);
  v_as_needed_reason := case when v_attrs ? 'asNeededReason' then nullif(trim((v_attrs -> 'asNeededReason') #>> '{}'), '') else null end;
  v_max := case when v_attrs ? 'maxPerDay' then ((v_attrs -> 'maxPerDay') #>> '{}')::numeric else null end;
  v_starts := case when v_attrs ? 'startsOn' then ((v_attrs -> 'startsOn') #>> '{}')::date else (now() at time zone 'UTC')::date end;
  v_ends := case when v_attrs ? 'endsOn' then ((v_attrs -> 'endsOn') #>> '{}')::date else null end;
  v_prescriber := case when v_attrs ? 'prescriber' then nullif(trim((v_attrs -> 'prescriber') #>> '{}'), '') else null end;
  v_double := coalesce(case when v_attrs ? 'requiresDoubleCheck' then ((v_attrs -> 'requiresDoubleCheck') #>> '{}')::boolean else null end, false);
  if v_dose is null or v_dose <= 0 then
    raise exception 'an order needs a dose above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_unit is null or length(v_unit) > 50 then
    raise exception 'an order needs a dose unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_route is not null and length(v_route) > 100 then
    raise exception 'route is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if not v_as_needed and v_schedule is null then
    raise exception 'an order needs a schedule unless it is given as needed' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_schedule is not null then
    if jsonb_typeof(v_schedule) <> 'object' or not (v_schedule ? 'times' or v_schedule ? 'everyHours') then
      raise exception 'a schedule is an object with times or everyHours' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'times' and (jsonb_typeof(v_schedule -> 'times') <> 'array' or jsonb_array_length(v_schedule -> 'times') = 0 or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'times') t
      where jsonb_typeof(t) <> 'string' or (t #>> '{}') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    )) then
      raise exception 'schedule times are HH:MM strings' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'everyHours' and (jsonb_typeof(v_schedule -> 'everyHours') <> 'number' or (v_schedule ->> 'everyHours') !~ '^[0-9]+$' or (v_schedule ->> 'everyHours')::integer not between 1 and 24) then
      raise exception 'schedule everyHours is a whole number of hours from 1 to 24' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'startTime' and (jsonb_typeof(v_schedule -> 'startTime') <> 'string' or (v_schedule ->> 'startTime') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then
      raise exception 'schedule startTime is an HH:MM string' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'weekdays' and (jsonb_typeof(v_schedule -> 'weekdays') <> 'array' or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'weekdays') d
      where jsonb_typeof(d) <> 'number' or (d #>> '{}') !~ '^[1-7]$'
    )) then
      raise exception 'schedule weekdays are 1 (Monday) to 7 (Sunday)' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
  end if;
  if v_as_needed_reason is not null and length(v_as_needed_reason) > 500 then
    raise exception 'asNeededReason is at most 500 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_max is not null and v_max <= 0 then
    raise exception 'maxPerDay is above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_starts is null then
    raise exception 'an order needs a start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_ends is not null and v_ends < v_starts then
    raise exception 'an order ends on or after its start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_prescriber is not null and length(v_prescriber) > 300 then
    raise exception 'prescriber is at most 300 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_medication_order_prescribe"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using prescribe_medication.tenant, prescribe_medication.subject_type, prescribe_medication.subject_id, prescribe_medication.medication_id;
    end if;
  end;
  insert into "better_supabase"."medication_orders" ("tenant_id", "subject_type", "subject_id", "medication_id", "dose", "dose_unit", "route", "schedule", "as_needed", "as_needed_reason", "max_per_day", "starts_on", "ends_on", "prescriber", "source", "external_id", "requires_double_check", "created_by")
    values (prescribe_medication.tenant, prescribe_medication.subject_type, prescribe_medication.subject_id, v_medication."id", v_dose, v_unit, v_route, v_schedule, v_as_needed, v_as_needed_reason, v_max, v_starts, v_ends, v_prescriber, 'prescriber', null, v_double, (select auth.uid()))
    returning * into v_row;
  perform "better_supabase".emit_event('medication_order.created', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.created',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication prescribed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_medication_order_prescribe"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."prescribe_medication"(uuid, text, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."prescribe_medication"(uuid, text, text, uuid, jsonb) to authenticated, service_role;

-- Imports orders from a pharmacy or prescribing system. Each item has
-- subjectType, subjectId, externalId, a medicationId or a catalog item under
-- medication, and the order fields prescribe_medication takes. An item whose
-- externalId was imported before is skipped, so the import can run again.
create or replace function "better_supabase"."import_medication_orders"(tenant uuid, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
  v_medication "better_supabase"."medications"%rowtype;
  v_item jsonb;
  v_external text;
  v_created jsonb := '[]'::jsonb;
  v_skipped integer := 0;
  v_name text;
  v_med_unit text;
  v_system text;
  v_code text;
  v_form text;
  v_strength text;
  v_high_risk boolean;
  v_dose numeric;
  v_unit text;
  v_route text;
  v_schedule jsonb;
  v_as_needed boolean;
  v_as_needed_reason text;
  v_max numeric;
  v_starts date;
  v_ends date;
  v_prescriber text;
  v_double boolean;
begin
  if import_medication_orders.items is null or jsonb_typeof(import_medication_orders.items) <> 'array' then
    raise exception 'items is an array' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(import_medication_orders.items) loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'each item is an object' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    v_external := nullif(trim(v_item ->> 'externalId'), '');
    if v_external is null then
      raise exception 'each imported order needs an externalId' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if exists (select 1 from "better_supabase"."medication_orders" x where x."tenant_id" = import_medication_orders.tenant and x."external_id" = v_external) then
      v_skipped := v_skipped + 1;
      continue;
    end if;
    if not (case (v_item ->> 'subjectType')
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."organization_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."tenant_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."organization_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."organization_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = ((v_item ->> 'subjectId'))::uuid and s."organization_id" = better_supabase.try_column_type(import_medication_orders.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"((v_item ->> 'subjectType'), (v_item ->> 'subjectId'), 'read')) then
      raise exception 'the record isn''t in this organization' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if jsonb_typeof(v_item -> 'medication') = 'object' then
      v_name := nullif(trim((v_item -> 'medication') ->> 'name'), '');
  v_med_unit := nullif(trim((v_item -> 'medication') ->> 'unit'), '');
  v_system := coalesce(nullif(trim((v_item -> 'medication') ->> 'codeSystem'), ''), 'custom');
  v_code := nullif(trim((v_item -> 'medication') ->> 'code'), '');
  v_form := nullif(trim((v_item -> 'medication') ->> 'form'), '');
  v_strength := nullif(trim((v_item -> 'medication') ->> 'strength'), '');
  v_high_risk := coalesce(((v_item -> 'medication') ->> 'highRisk')::boolean, false);
  if v_name is null or length(v_name) > 300 then
    raise exception 'a medication needs a name of at most 300 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_med_unit is null or length(v_med_unit) > 50 then
    raise exception 'a medication needs a unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system is null or v_system not in ('gtin', 'hpk', 'atc', 'rxnorm', 'custom') then
    raise exception 'code_system is gtin, hpk, atc, rxnorm or custom' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_code is not null and length(v_code) > 100 then
    raise exception 'a code is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if v_system <> 'custom' and v_code is null then
    raise exception 'a medication from a catalog needs its code' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  if coalesce(length(v_form), 0) > 100 or coalesce(length(v_strength), 0) > 100 then
    raise exception 'form and strength are at most 100 characters' using errcode = '22023', hint = 'MEDICATION_INVALID';
  end if;
  select * into v_medication from "better_supabase"."medications" x
  where x."tenant_id" = import_medication_orders.tenant and x."code_system" = v_system and x."code" = v_code
  for update;
  if found then
    update "better_supabase"."medications" x set
    "name" = v_name,
    "code_system" = v_system,
    "code" = v_code,
    "form" = v_form,
    "strength" = v_strength,
    "unit" = v_med_unit,
    "high_risk" = v_high_risk,
    "updated_at" = now()
    where x."id" = v_medication."id"
    returning x.* into v_medication;
  else
    insert into "better_supabase"."medications" ("tenant_id", "name", "code_system", "code", "form", "strength", "unit", "high_risk")
    values (import_medication_orders.tenant, v_name, v_system, v_code, v_form, v_strength, v_med_unit, v_high_risk)
    returning * into v_medication;
  end if;
    else
      select * into v_medication from "better_supabase"."medications" x
      where x."id" = (v_item ->> 'medicationId')::uuid and x."tenant_id" = import_medication_orders.tenant;
      if not found then
        raise exception 'medication not found' using errcode = 'P0002', hint = 'MEDICATION_NOT_FOUND';
      end if;
    end if;
    v_dose := case when v_item ? 'dose' then ((v_item -> 'dose') #>> '{}')::numeric else null end;
  v_unit := case when v_item ? 'doseUnit' then nullif(trim((v_item -> 'doseUnit') #>> '{}'), '') else v_medication."unit" end;
  v_route := case when v_item ? 'route' then nullif(trim((v_item -> 'route') #>> '{}'), '') else null end;
  v_schedule := case when v_item ? 'schedule' then nullif((v_item -> 'schedule'), 'null'::jsonb) else null end;
  v_as_needed := coalesce(case when v_item ? 'asNeeded' then ((v_item -> 'asNeeded') #>> '{}')::boolean else null end, false);
  v_as_needed_reason := case when v_item ? 'asNeededReason' then nullif(trim((v_item -> 'asNeededReason') #>> '{}'), '') else null end;
  v_max := case when v_item ? 'maxPerDay' then ((v_item -> 'maxPerDay') #>> '{}')::numeric else null end;
  v_starts := case when v_item ? 'startsOn' then ((v_item -> 'startsOn') #>> '{}')::date else (now() at time zone 'UTC')::date end;
  v_ends := case when v_item ? 'endsOn' then ((v_item -> 'endsOn') #>> '{}')::date else null end;
  v_prescriber := case when v_item ? 'prescriber' then nullif(trim((v_item -> 'prescriber') #>> '{}'), '') else null end;
  v_double := coalesce(case when v_item ? 'requiresDoubleCheck' then ((v_item -> 'requiresDoubleCheck') #>> '{}')::boolean else null end, false);
    if v_dose is null or v_dose <= 0 then
    raise exception 'an order needs a dose above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_unit is null or length(v_unit) > 50 then
    raise exception 'an order needs a dose unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_route is not null and length(v_route) > 100 then
    raise exception 'route is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if not v_as_needed and v_schedule is null then
    raise exception 'an order needs a schedule unless it is given as needed' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_schedule is not null then
    if jsonb_typeof(v_schedule) <> 'object' or not (v_schedule ? 'times' or v_schedule ? 'everyHours') then
      raise exception 'a schedule is an object with times or everyHours' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'times' and (jsonb_typeof(v_schedule -> 'times') <> 'array' or jsonb_array_length(v_schedule -> 'times') = 0 or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'times') t
      where jsonb_typeof(t) <> 'string' or (t #>> '{}') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    )) then
      raise exception 'schedule times are HH:MM strings' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'everyHours' and (jsonb_typeof(v_schedule -> 'everyHours') <> 'number' or (v_schedule ->> 'everyHours') !~ '^[0-9]+$' or (v_schedule ->> 'everyHours')::integer not between 1 and 24) then
      raise exception 'schedule everyHours is a whole number of hours from 1 to 24' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'startTime' and (jsonb_typeof(v_schedule -> 'startTime') <> 'string' or (v_schedule ->> 'startTime') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then
      raise exception 'schedule startTime is an HH:MM string' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'weekdays' and (jsonb_typeof(v_schedule -> 'weekdays') <> 'array' or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'weekdays') d
      where jsonb_typeof(d) <> 'number' or (d #>> '{}') !~ '^[1-7]$'
    )) then
      raise exception 'schedule weekdays are 1 (Monday) to 7 (Sunday)' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
  end if;
  if v_as_needed_reason is not null and length(v_as_needed_reason) > 500 then
    raise exception 'asNeededReason is at most 500 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_max is not null and v_max <= 0 then
    raise exception 'maxPerDay is above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_starts is null then
    raise exception 'an order needs a start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_ends is not null and v_ends < v_starts then
    raise exception 'an order ends on or after its start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_prescriber is not null and length(v_prescriber) > 300 then
    raise exception 'prescriber is at most 300 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
    
    insert into "better_supabase"."medication_orders" ("tenant_id", "subject_type", "subject_id", "medication_id", "dose", "dose_unit", "route", "schedule", "as_needed", "as_needed_reason", "max_per_day", "starts_on", "ends_on", "prescriber", "source", "external_id", "requires_double_check", "created_by")
    values (import_medication_orders.tenant, v_item ->> 'subjectType', v_item ->> 'subjectId', v_medication."id", v_dose, v_unit, v_route, v_schedule, v_as_needed, v_as_needed_reason, v_max, v_starts, v_ends, v_prescriber, coalesce(nullif(v_item ->> 'source', ''), 'import'), v_external, v_double, (select auth.uid()))
    returning * into v_row;
    perform "better_supabase".emit_event('medication_order.created', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.created',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication prescribed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
    v_created := v_created || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at"));
  end loop;
  return jsonb_build_object('created', v_created, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."import_medication_orders"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_medication_orders"(uuid, jsonb) to service_role;

-- Changes an order's dose, unit, route, schedule, as-needed fields, dates,
-- prescriber, double check or extra columns (fields); a key attrs leaves out
-- keeps its value. The
-- planned doses after now are removed for planning to make again.
create or replace function "better_supabase"."update_medication_order"(order_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
  v_attrs jsonb := coalesce(update_medication_order.attrs, '{}'::jsonb);
  v_dose numeric;
  v_unit text;
  v_route text;
  v_schedule jsonb;
  v_as_needed boolean;
  v_as_needed_reason text;
  v_max numeric;
  v_starts date;
  v_ends date;
  v_prescriber text;
  v_double boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."medication_orders" x where x."id" = update_medication_order.order_id for update;
  if not found then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.read'), false)) then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to prescribe medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_row."status" = 'stopped' then
    raise exception 'the medication order is stopped' using errcode = '22023', hint = 'MEDICATION_ORDER_INACTIVE';
  end if;
  if jsonb_typeof(v_attrs) <> 'object' then
    raise exception 'attrs is an object' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  v_dose := case when v_attrs ? 'dose' then ((v_attrs -> 'dose') #>> '{}')::numeric else v_row."dose" end;
  v_unit := case when v_attrs ? 'doseUnit' then nullif(trim((v_attrs -> 'doseUnit') #>> '{}'), '') else v_row."dose_unit" end;
  v_route := case when v_attrs ? 'route' then nullif(trim((v_attrs -> 'route') #>> '{}'), '') else v_row."route" end;
  v_schedule := case when v_attrs ? 'schedule' then nullif((v_attrs -> 'schedule'), 'null'::jsonb) else v_row."schedule" end;
  v_as_needed := coalesce(case when v_attrs ? 'asNeeded' then ((v_attrs -> 'asNeeded') #>> '{}')::boolean else v_row."as_needed" end, false);
  v_as_needed_reason := case when v_attrs ? 'asNeededReason' then nullif(trim((v_attrs -> 'asNeededReason') #>> '{}'), '') else v_row."as_needed_reason" end;
  v_max := case when v_attrs ? 'maxPerDay' then ((v_attrs -> 'maxPerDay') #>> '{}')::numeric else v_row."max_per_day" end;
  v_starts := case when v_attrs ? 'startsOn' then ((v_attrs -> 'startsOn') #>> '{}')::date else v_row."starts_on" end;
  v_ends := case when v_attrs ? 'endsOn' then ((v_attrs -> 'endsOn') #>> '{}')::date else v_row."ends_on" end;
  v_prescriber := case when v_attrs ? 'prescriber' then nullif(trim((v_attrs -> 'prescriber') #>> '{}'), '') else v_row."prescriber" end;
  v_double := coalesce(case when v_attrs ? 'requiresDoubleCheck' then ((v_attrs -> 'requiresDoubleCheck') #>> '{}')::boolean else v_row."requires_double_check" end, false);
  if v_dose is null or v_dose <= 0 then
    raise exception 'an order needs a dose above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_unit is null or length(v_unit) > 50 then
    raise exception 'an order needs a dose unit of at most 50 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_route is not null and length(v_route) > 100 then
    raise exception 'route is at most 100 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if not v_as_needed and v_schedule is null then
    raise exception 'an order needs a schedule unless it is given as needed' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_schedule is not null then
    if jsonb_typeof(v_schedule) <> 'object' or not (v_schedule ? 'times' or v_schedule ? 'everyHours') then
      raise exception 'a schedule is an object with times or everyHours' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'times' and (jsonb_typeof(v_schedule -> 'times') <> 'array' or jsonb_array_length(v_schedule -> 'times') = 0 or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'times') t
      where jsonb_typeof(t) <> 'string' or (t #>> '{}') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    )) then
      raise exception 'schedule times are HH:MM strings' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'everyHours' and (jsonb_typeof(v_schedule -> 'everyHours') <> 'number' or (v_schedule ->> 'everyHours') !~ '^[0-9]+$' or (v_schedule ->> 'everyHours')::integer not between 1 and 24) then
      raise exception 'schedule everyHours is a whole number of hours from 1 to 24' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'startTime' and (jsonb_typeof(v_schedule -> 'startTime') <> 'string' or (v_schedule ->> 'startTime') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then
      raise exception 'schedule startTime is an HH:MM string' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
    if v_schedule ? 'weekdays' and (jsonb_typeof(v_schedule -> 'weekdays') <> 'array' or exists (
      select 1 from jsonb_array_elements(v_schedule -> 'weekdays') d
      where jsonb_typeof(d) <> 'number' or (d #>> '{}') !~ '^[1-7]$'
    )) then
      raise exception 'schedule weekdays are 1 (Monday) to 7 (Sunday)' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
    end if;
  end if;
  if v_as_needed_reason is not null and length(v_as_needed_reason) > 500 then
    raise exception 'asNeededReason is at most 500 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_max is not null and v_max <= 0 then
    raise exception 'maxPerDay is above zero' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_starts is null then
    raise exception 'an order needs a start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_ends is not null and v_ends < v_starts then
    raise exception 'an order ends on or after its start date' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_prescriber is not null and length(v_prescriber) > 300 then
    raise exception 'prescriber is at most 300 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  
  update "better_supabase"."medication_orders" x set
    "dose" = v_dose,
    "dose_unit" = v_unit,
    "route" = v_route,
    "schedule" = v_schedule,
    "as_needed" = v_as_needed,
    "as_needed_reason" = v_as_needed_reason,
    "max_per_day" = v_max,
    "starts_on" = v_starts,
    "ends_on" = v_ends,
    "prescriber" = v_prescriber,
    "requires_double_check" = v_double,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning x.* into v_row;
  delete from "better_supabase"."medication_administrations" x where x."order_id" = v_row."id" and x."status" = 'planned' and x."scheduled_at" > now();
  perform "better_supabase".emit_event('medication_order.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.updated',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication order changed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_medication_order"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_medication_order"(uuid, jsonb) to authenticated, service_role;

-- Approves an order with the caller's completed signature on it (subject type
-- medication_order, the order's id). Needs the signatures module.
create or replace function "better_supabase"."approve_medication_order"(order_id uuid, signature_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."medication_orders" x where x."id" = approve_medication_order.order_id for update;
  if not found then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.read'), false)) then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to prescribe medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if approve_medication_order.signature_id is null then
    raise exception 'approving an order needs a signature' using errcode = '22023', hint = 'MEDICATION_SIGNATURE_INVALID';
  end if;
  if approve_medication_order.signature_id is not null and not exists (
    select 1 from "better_supabase"."signatures" sg
    join "better_supabase"."signature_requests" sr on sr."id" = sg."request_id"
    where sg."id" = approve_medication_order.signature_id
      and sg."signer" = (select auth.uid())
      and sr."status" = 'completed'
      and sr."tenant_id" = v_row."tenant_id"
      and sr."subject_type" = 'medication_order'
      and sr."subject_id" = v_row."id"::text
  ) then
    raise exception 'the signature isn''t your completed signature on this record' using errcode = '22023', hint = 'MEDICATION_SIGNATURE_INVALID';
  end if;
  update "better_supabase"."medication_orders" x set "signature_id" = approve_medication_order.signature_id, "updated_at" = now()
  where x."id" = v_row."id"
  returning x.* into v_row;
  perform "better_supabase".emit_event('medication_order.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.updated',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication order approved',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."approve_medication_order"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."approve_medication_order"(uuid, uuid) to authenticated, service_role;

-- Pauses an active order (paused true) or resumes a paused one. A paused
-- order gets no planned doses; the ones after now are removed.
create or replace function "better_supabase"."pause_medication_order"(order_id uuid, paused boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
  v_status text := case when coalesce(pause_medication_order.paused, true) then 'paused' else 'active' end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."medication_orders" x where x."id" = pause_medication_order.order_id for update;
  if not found then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.read'), false)) then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to prescribe medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_row."status" = 'stopped' then
    raise exception 'the medication order is stopped' using errcode = '22023', hint = 'MEDICATION_ORDER_INACTIVE';
  end if;
  if v_row."status" = v_status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."medication_orders" x set "status" = v_status, "updated_at" = now()
  where x."id" = v_row."id"
  returning x.* into v_row;
  if v_status = 'paused' then
    delete from "better_supabase"."medication_administrations" x where x."order_id" = v_row."id" and x."status" = 'planned' and x."scheduled_at" > now();
    perform "better_supabase".emit_event('medication_order.paused', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.paused',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication order paused',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
  else
    perform "better_supabase".emit_event('medication_order.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status"), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.updated',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication order resumed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."pause_medication_order"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pause_medication_order"(uuid, boolean) to authenticated, service_role;

-- Stops an order for good, with the reason. The planned doses after now are
-- removed; the doses already recorded stay on the chart.
create or replace function "better_supabase"."stop_medication_order"(order_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_orders"%rowtype;
  v_reason text := nullif(trim(stop_medication_order.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."medication_orders" x where x."id" = stop_medication_order.order_id for update;
  if not found then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.read'), false)) then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'medications.prescribe'), false)) then
    raise exception 'not allowed to prescribe medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_reason is null then
    raise exception 'stopping an order needs a reason' using errcode = '22023', hint = 'MEDICATION_REASON_REQUIRED';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_row."status" = 'stopped' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_medication_order_stop"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."medication_orders" x set "status" = 'stopped', "stopped_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning x.* into v_row;
  delete from "better_supabase"."medication_administrations" x where x."order_id" = v_row."id" and x."status" = 'planned' and x."scheduled_at" > now();
  perform "better_supabase".emit_event('medication_order.stopped', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'reason', v_reason), 'medication-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_order.stopped',
    category => 'data',
    target_type => 'medication_order',
    record_id => v_row."id"::text,
    summary => 'Medication order stopped',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."id", 'medicationId', v_row."medication_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'reason', v_reason)
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_medication_order_stop"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'medicationId', v_row."medication_id", 'dose', v_row."dose", 'doseUnit', v_row."dose_unit", 'route', v_row."route", 'schedule', v_row."schedule", 'asNeeded', v_row."as_needed", 'asNeededReason', v_row."as_needed_reason", 'maxPerDay', v_row."max_per_day", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'prescriber', v_row."prescriber", 'source', v_row."source", 'externalId', v_row."external_id", 'requiresDoubleCheck', v_row."requires_double_check", 'status', v_row."status", 'stoppedReason', v_row."stopped_reason", 'signatureId', v_row."signature_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."stop_medication_order"(uuid, text) from public, anon;
grant execute on function "better_supabase"."stop_medication_order"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."medication_orders_of"(subject_type text, subject_id text, include_stopped boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'medicationId', x."medication_id", 'dose', x."dose", 'doseUnit', x."dose_unit", 'route', x."route", 'schedule', x."schedule", 'asNeeded', x."as_needed", 'asNeededReason', x."as_needed_reason", 'maxPerDay', x."max_per_day", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'prescriber', x."prescriber", 'source', x."source", 'externalId', x."external_id", 'requiresDoubleCheck', x."requires_double_check", 'status', x."status", 'stoppedReason', x."stopped_reason", 'signatureId', x."signature_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('medication', jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'name', y."name", 'codeSystem', y."code_system", 'code', y."code", 'form', y."form", 'strength', y."strength", 'unit', y."unit", 'highRisk', y."high_risk", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at")) order by x."starts_on" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."medication_orders" x
  join "better_supabase"."medications" y on y."tenant_id" = x."tenant_id" and y."id" = x."medication_id"
  where x."subject_type" = medication_orders_of.subject_type
    and x."subject_id" = medication_orders_of.subject_id
    and (coalesce(medication_orders_of.include_stopped, false) or x."status" <> 'stopped')
$$;
revoke execute on function "better_supabase"."medication_orders_of"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."medication_orders_of"(text, text, boolean) to authenticated, service_role;

-- Plans the doses of the organization's active scheduled orders from now
-- until `until` (at most 31 days ahead), in the block's time zone. A dose
-- already planned is kept, so the planner can run on a timer. Returns how many
-- doses it planned.
create or replace function "better_supabase"."plan_medication_administrations"(tenant uuid, until timestamptz)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_order "better_supabase"."medication_orders"%rowtype;
  v_until timestamptz;
  v_today date := (now() at time zone 'UTC')::date;
  v_last date;
  v_count integer := 0;
  v_planned integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', plan_medication_administrations.tenant, 'medications.manage'), false)) then
    raise exception 'not allowed to plan medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if plan_medication_administrations.until is null then
    raise exception 'planning needs an end time' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  v_until := least(plan_medication_administrations.until, now() + interval '31 days');
  v_last := (v_until at time zone 'UTC')::date;
  for v_order in
    select * from "better_supabase"."medication_orders" x
    where x."tenant_id" = plan_medication_administrations.tenant
      and x."status" = 'active'
      and x."schedule" is not null
      and x."starts_on" <= v_last
      and (x."ends_on" is null or x."ends_on" >= v_today)
  loop
    insert into "better_supabase"."medication_administrations" ("tenant_id", "order_id", "scheduled_at", "status", "dose")
    select v_order."tenant_id", v_order."id", s.at, 'planned', v_order."dose"
    from (
      select ((d.day + make_interval(mins => t.minute)) at time zone 'UTC') as at
      from generate_series(0, least(coalesce(v_order."ends_on", v_last), v_last) - greatest(v_order."starts_on", v_today)) as g(n)
      cross join lateral (select greatest(v_order."starts_on", v_today) + g.n as day) d
      cross join lateral (
        select split_part(x #>> '{}', ':', 1)::integer * 60 + split_part(x #>> '{}', ':', 2)::integer as minute
        from jsonb_array_elements(coalesce(v_order."schedule" -> 'times', '[]'::jsonb)) x
        union
        select coalesce(split_part(v_order."schedule" ->> 'startTime', ':', 1)::integer * 60 + split_part(v_order."schedule" ->> 'startTime', ':', 2)::integer, 0) + k * (v_order."schedule" ->> 'everyHours')::integer * 60
        from generate_series(0, 23) k
        where v_order."schedule" ? 'everyHours' and coalesce(split_part(v_order."schedule" ->> 'startTime', ':', 1)::integer * 60 + split_part(v_order."schedule" ->> 'startTime', ':', 2)::integer, 0) + k * (v_order."schedule" ->> 'everyHours')::integer * 60 < 1440
      ) t
      where not (v_order."schedule" ? 'weekdays')
        or extract(isodow from d.day)::integer in (select (w #>> '{}')::integer from jsonb_array_elements(v_order."schedule" -> 'weekdays') w)
    ) s
    where s.at > now() and s.at <= v_until
    on conflict ("order_id", "scheduled_at") do nothing;
    get diagnostics v_planned = row_count;
    v_count := v_count + v_planned;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."plan_medication_administrations"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."plan_medication_administrations"(uuid, timestamptz) to authenticated, service_role;

-- Records a planned or missed dose as given, refused or skipped. refused and
-- skipped need a reason. A dose of a high-risk medication, or of an order that
-- requires it, needs checked_by: another member who may administer.

create or replace function "better_supabase"."record_medication_administration"(administration_id uuid, status text, dose numeric default null, reason text default null, checked_by uuid default null, note text default null, signature_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_administrations"%rowtype;
  v_order "better_supabase"."medication_orders"%rowtype;
  v_status text := lower(trim(record_medication_administration.status));
  v_reason text := nullif(trim(record_medication_administration.reason), '');
  v_dose numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."medication_administrations" x where x."id" = record_medication_administration.administration_id for update;
  if not found then
    raise exception 'medication dose not found' using errcode = 'P0002', hint = 'MEDICATION_ADMINISTRATION_NOT_FOUND';
  end if;
  select * into v_order from "better_supabase"."medication_orders" x where x."id" = v_row."order_id";
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'medications.read'), false)) then
    raise exception 'medication dose not found' using errcode = 'P0002', hint = 'MEDICATION_ADMINISTRATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_order."tenant_id", 'medications.administer'), false) and coalesce("better_supabase"."can_subject"(v_order."subject_type", v_order."subject_id", 'read'), false))) then
    raise exception 'not allowed to administer medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if v_status is null or v_status not in ('given', 'refused', 'skipped') then
    raise exception 'a dose is recorded as given, refused or skipped' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
  end if;
  if v_row."status" not in ('planned', 'missed') then
    raise exception 'the dose is already recorded' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
  end if;
  if v_order."status" <> 'active' then
    raise exception 'the medication order isn''t active' using errcode = '22023', hint = 'MEDICATION_ORDER_INACTIVE';
  end if;
  if v_status in ('refused', 'skipped') and v_reason is null then
    raise exception 'a refused or skipped dose needs a reason' using errcode = '22023', hint = 'MEDICATION_REASON_REQUIRED';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
  end if;
  if v_status = 'given' then
    v_dose := coalesce(record_medication_administration.dose, v_row."dose", v_order."dose");
    if v_dose <= 0 then
      raise exception 'a dose is above zero' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
    end if;
    if (coalesce((select y."high_risk" from "better_supabase"."medications" y where y."tenant_id" = v_order."tenant_id" and y."id" = v_order."medication_id"), false) or v_order."requires_double_check") then
    if record_medication_administration.checked_by is null then
      raise exception 'this dose needs a second member to check it' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_REQUIRED';
    end if;
    if record_medication_administration.checked_by = (select auth.uid()) then
      raise exception 'the second check is by another member' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_SELF';
    end if;
    if not coalesce(coalesce(better_supabase.can_user(record_medication_administration.checked_by, 'tenant', v_order."tenant_id", 'medications.administer'), false), false) then
      raise exception 'the member who checks may administer medication in this organization' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_REQUIRED';
    end if;
  end if;
  end if;
  if record_medication_administration.signature_id is not null and not exists (
    select 1 from "better_supabase"."signatures" sg
    join "better_supabase"."signature_requests" sr on sr."id" = sg."request_id"
    where sg."id" = record_medication_administration.signature_id
      and sg."signer" = (select auth.uid())
      and sr."status" = 'completed'
      and sr."tenant_id" = v_order."tenant_id"
      and sr."subject_type" = 'medication_administration'
      and sr."subject_id" = v_row."id"::text
  ) then
    raise exception 'the signature isn''t your completed signature on this record' using errcode = '22023', hint = 'MEDICATION_SIGNATURE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_medication_administration_record"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_order."id", v_status;
    end if;
  end;
  update "better_supabase"."medication_administrations" x set
    "status" = v_status,
    "administered_at" = now(),
    "dose" = case when v_status = 'given' then v_dose else x."dose" end,
    "performer_id" = (select auth.uid()),
    "checked_by" = case when v_status = 'given' then record_medication_administration.checked_by end,
    "reason" = v_reason, "note" = nullif(trim(record_medication_administration.note), ''),
    "signature_id" = record_medication_administration.signature_id
  where x."id" = v_row."id"
  returning x.* into v_row;
  perform "better_supabase".emit_event('medication_administration.recorded', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at"), 'medication-orders/' || v_row."order_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_administration.recorded',
    category => 'data',
    target_type => 'medication_administration',
    record_id => v_row."id"::text,
    summary => 'Medication dose recorded',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_medication_administration_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'orderId', v_row."order_id", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at", 'status', v_row."status", 'dose', v_row."dose", 'performerId', v_row."performer_id", 'checkedBy', v_row."checked_by", 'reason', v_row."reason", 'note', v_row."note", 'signatureId', v_row."signature_id");
end;
$$;
revoke execute on function "better_supabase"."record_medication_administration"(uuid, text, numeric, text, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."record_medication_administration"(uuid, text, numeric, text, uuid, text, uuid) to authenticated, service_role;

-- Records a dose of an as-needed order, with the reason it was given. The
-- doses given in the last 24 hours plus this one stay within max_per_day.

create or replace function "better_supabase"."record_as_needed_administration"(order_id uuid, dose numeric default null, reason text default null, checked_by uuid default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_administrations"%rowtype;
  v_order "better_supabase"."medication_orders"%rowtype;
  v_reason text := nullif(trim(record_as_needed_administration.reason), '');
  v_dose numeric;
  v_given numeric;
  v_today date := (now() at time zone 'UTC')::date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_order from "better_supabase"."medication_orders" x where x."id" = record_as_needed_administration.order_id for update;
  if not found then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'medications.read'), false)) then
    raise exception 'medication order not found' using errcode = 'P0002', hint = 'MEDICATION_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_order."tenant_id", 'medications.administer'), false) and coalesce("better_supabase"."can_subject"(v_order."subject_type", v_order."subject_id", 'read'), false))) then
    raise exception 'not allowed to administer medication' using errcode = '42501', hint = 'MEDICATION_FORBIDDEN';
  end if;
  if not v_order."as_needed" then
    raise exception 'the order isn''t given as needed' using errcode = '22023', hint = 'MEDICATION_ORDER_INVALID';
  end if;
  if v_order."status" <> 'active' or v_order."starts_on" > v_today or v_order."ends_on" < v_today then
    raise exception 'the medication order isn''t active' using errcode = '22023', hint = 'MEDICATION_ORDER_INACTIVE';
  end if;
  if v_reason is null then
    raise exception 'an as-needed dose needs the reason it was given' using errcode = '22023', hint = 'MEDICATION_REASON_REQUIRED';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
  end if;
  v_dose := coalesce(record_as_needed_administration.dose, v_order."dose");
  if v_dose <= 0 then
    raise exception 'a dose is above zero' using errcode = '22023', hint = 'MEDICATION_ADMINISTRATION_INVALID';
  end if;
  if v_order."max_per_day" is not null then
    select coalesce(sum(x."dose"), 0) into v_given from "better_supabase"."medication_administrations" x
    where x."order_id" = v_order."id" and x."status" = 'given' and x."administered_at" > now() - interval '24 hours';
    if v_given + v_dose > v_order."max_per_day" then
      raise exception 'this dose goes over the most the order allows in 24 hours' using errcode = '22023', hint = 'MEDICATION_MAX_DOSE_EXCEEDED';
    end if;
  end if;
  if (coalesce((select y."high_risk" from "better_supabase"."medications" y where y."tenant_id" = v_order."tenant_id" and y."id" = v_order."medication_id"), false) or v_order."requires_double_check") then
    if record_as_needed_administration.checked_by is null then
      raise exception 'this dose needs a second member to check it' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_REQUIRED';
    end if;
    if record_as_needed_administration.checked_by = (select auth.uid()) then
      raise exception 'the second check is by another member' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_SELF';
    end if;
    if not coalesce(coalesce(better_supabase.can_user(record_as_needed_administration.checked_by, 'tenant', v_order."tenant_id", 'medications.administer'), false), false) then
      raise exception 'the member who checks may administer medication in this organization' using errcode = '22023', hint = 'MEDICATION_DOUBLE_CHECK_REQUIRED';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_medication_administration_record"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_order."id", 'given';
    end if;
  end;
  insert into "better_supabase"."medication_administrations" ("tenant_id", "order_id", "administered_at", "status", "dose", "performer_id", "checked_by", "reason", "note")
  values (v_order."tenant_id", v_order."id", now(), 'given', v_dose, (select auth.uid()), record_as_needed_administration.checked_by, v_reason, nullif(trim(record_as_needed_administration.note), ''))
  returning * into v_row;
  perform "better_supabase".emit_event('medication_administration.recorded', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at"), 'medication-orders/' || v_row."order_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_administration.recorded',
    category => 'data',
    target_type => 'medication_administration',
    record_id => v_row."id"::text,
    summary => 'Medication dose recorded',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_medication_administration_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'orderId', v_row."order_id", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at", 'status', v_row."status", 'dose', v_row."dose", 'performerId', v_row."performer_id", 'checkedBy', v_row."checked_by", 'reason', v_row."reason", 'note', v_row."note", 'signatureId', v_row."signature_id");
end;
$$;
revoke execute on function "better_supabase"."record_as_needed_administration"(uuid, numeric, text, uuid, text) from public, anon;
grant execute on function "better_supabase"."record_as_needed_administration"(uuid, numeric, text, uuid, text) to authenticated, service_role;

-- Marks the planned doses more than 60 minutes past their time as missed,
-- and tells the members who manage medication. Run it on a timer.
create or replace function "better_supabase"."mark_missed_medication_administrations"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."medication_administrations"%rowtype;
  v_order "better_supabase"."medication_orders"%rowtype;
  v_count integer := 0;
  v_claims text;
  v_case_kind uuid;
begin
  for v_row in
    update "better_supabase"."medication_administrations" x set "status" = 'missed'
    where x."status" = 'planned' and x."scheduled_at" < now() - interval '60 minutes'
    returning x.*
  loop
    select * into v_order from "better_supabase"."medication_orders" x where x."id" = v_row."order_id";
    perform "better_supabase".emit_event('medication_administration.missed', jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at"), 'medication-orders/' || v_row."order_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/medications');
  perform better_supabase.audit_event(
    event_type => 'medication_administration.missed',
    category => 'data',
    target_type => 'medication_administration',
    record_id => v_row."id"::text,
    summary => 'Medication dose missed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'medicationOrderId', v_row."order_id", 'medicationAdministrationId', v_row."id", 'subjectType', v_order."subject_type", 'subjectId', v_order."subject_id", 'status', v_row."status", 'scheduledAt', v_row."scheduled_at", 'administeredAt', v_row."administered_at")
  );
    if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'medication_administration.missed',
      'tenant', v_row."tenant_id",
      'actor', (select auth.uid()),
      'subject_type', v_order."subject_type",
      'subject_id', v_order."subject_id"::text,
      'summary', 'A medication dose was missed',
      'permission', 'medications.manage',
      'watchers', false,
      'key', 'medication_administration.missed:' || v_row."id"::text,
      'data', jsonb_build_object('medicationOrderId', v_order."id", 'scheduledAt', v_row."scheduled_at")
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
    select y."id" into v_case_kind from "better_supabase"."case_kinds" y
    where y."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."case_kinds")."tenant_id") and y."key" = 'incident' and y."archived_at" is null;
    if v_case_kind is null then
      perform "better_supabase"."ensure_case_kinds"(v_row."tenant_id");
      select y."id" into v_case_kind from "better_supabase"."case_kinds" y
    where y."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."case_kinds")."tenant_id") and y."key" = 'incident' and y."archived_at" is null;
    end if;
    if v_case_kind is not null then
      perform "better_supabase"."open_case_as"(v_case_kind, jsonb_build_object(
        'title', left('Missed dose: ' || coalesce((select z."name" from "better_supabase"."medications" z where z."id" = v_order."medication_id"), 'medication')
          || ' at ' || to_char(v_row."scheduled_at" at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), 200),
        'source', 'internal',
        'occurredAt', v_row."scheduled_at",
        'originType', v_order."subject_type",
        'originId', v_order."subject_id"
      ), null);
    end if;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."mark_missed_medication_administrations"() from public, anon, authenticated;
grant execute on function "better_supabase"."mark_missed_medication_administrations"() to service_role;

-- The orders of a record that run between since and until (today in the
-- block's time zone by default), with their medication, and the doses
-- planned or recorded in that range.
create or replace function "better_supabase"."medication_chart"(subject_type text, subject_id text, since timestamptz default null, until timestamptz default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with bounds as (
    select
      coalesce(medication_chart.since, (date_trunc('day', now() at time zone 'UTC') at time zone 'UTC')) as since,
      coalesce(medication_chart.until, ((date_trunc('day', now() at time zone 'UTC') + interval '1 day') at time zone 'UTC')) as until
  )
  select jsonb_build_object(
    'since', b.since,
    'until', b.until,
    'orders', coalesce((
      select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'medicationId', x."medication_id", 'dose', x."dose", 'doseUnit', x."dose_unit", 'route', x."route", 'schedule', x."schedule", 'asNeeded', x."as_needed", 'asNeededReason', x."as_needed_reason", 'maxPerDay', x."max_per_day", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'prescriber', x."prescriber", 'source', x."source", 'externalId', x."external_id", 'requiresDoubleCheck', x."requires_double_check", 'status', x."status", 'stoppedReason', x."stopped_reason", 'signatureId', x."signature_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('medication', jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'name', y."name", 'codeSystem', y."code_system", 'code', y."code", 'form', y."form", 'strength', y."strength", 'unit', y."unit", 'highRisk', y."high_risk", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at")) order by x."starts_on", x."id")
      from "better_supabase"."medication_orders" x
      join "better_supabase"."medications" y on y."tenant_id" = x."tenant_id" and y."id" = x."medication_id"
      where x."subject_type" = medication_chart.subject_type
        and x."subject_id" = medication_chart.subject_id
        and x."starts_on" <= (b.until at time zone 'UTC')::date
        and (x."ends_on" is null or x."ends_on" >= (b.since at time zone 'UTC')::date)
    ), '[]'::jsonb),
    'administrations', coalesce((
      select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'orderId', z."order_id", 'scheduledAt', z."scheduled_at", 'administeredAt', z."administered_at", 'status', z."status", 'dose', z."dose", 'performerId', z."performer_id", 'checkedBy', z."checked_by", 'reason', z."reason", 'note', z."note", 'signatureId', z."signature_id") order by coalesce(z."scheduled_at", z."administered_at"), z."id")
      from "better_supabase"."medication_administrations" z
      join "better_supabase"."medication_orders" x on x."tenant_id" = z."tenant_id" and x."id" = z."order_id"
      where x."subject_type" = medication_chart.subject_type
        and x."subject_id" = medication_chart.subject_id
        and coalesce(z."scheduled_at", z."administered_at") >= b.since
        and coalesce(z."scheduled_at", z."administered_at") < b.until
    ), '[]'::jsonb)
  )
  from bounds b
$$;
revoke execute on function "better_supabase"."medication_chart"(text, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."medication_chart"(text, text, timestamptz, timestamptz) to authenticated, service_role;

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."medications_subject_merge"(subject_table text, keep text, drop text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_type text;
  v_keep text := keep;
  v_drop text := drop;
begin
  for v_type in select unnest(case subject_table when 'better_supabase.messages' then array['message'] when 'better_supabase.conversations' then array['conversation'] when 'better_supabase.channels' then array['channel'] when 'better_supabase.companies' then array['company'] when 'better_supabase.people' then array['person'] when 'better_supabase.deals' then array['deal'] when 'better_supabase.courses' then array['course'] when 'better_supabase.posts' then array['post'] when 'better_supabase.activities' then array['activity'] when 'better_supabase.quotes' then array['quote'] when 'better_supabase.work_items' then array['work_item'] when 'better_supabase.work_projects' then array['work_project'] when 'better_supabase.employees' then array['employee'] when 'better_supabase.ledger_accounts' then array['ledger_account'] when 'better_supabase.invoices' then array['invoice'] when 'better_supabase.products' then array['product'] when 'better_supabase.product_variants' then array['product_variant'] when 'better_supabase.rfqs' then array['rfq'] when 'better_supabase.tills' then array['till'] when 'better_supabase.orders' then array['order'] when 'better_supabase.calendar_events' then array['calendar_event'] when 'better_supabase.bookings' then array['booking'] when 'better_supabase.assets' then array['asset'] when 'better_supabase.asset_locations' then array['asset_location'] when 'better_supabase.leases' then array['lease'] when 'better_supabase.rentals' then array['rental'] when 'better_supabase.financing_agreements' then array['financing_agreement'] when 'better_supabase.subscriptions' then array['subscription'] when 'better_supabase.value_wallets' then array['value_wallet'] when 'better_supabase.custom_object_records' then array['custom_object_record'] when 'better_supabase.expense_reports' then array['expense_report'] when 'better_supabase.expense_lines' then array['expense_line'] when 'better_supabase.donation_funds' then array['donation_fund'] when 'better_supabase.warranty_claims' then array['warranty_claim'] when 'better_supabase.work_orders' then array['work_order'] when 'better_supabase.shipments' then array['shipment'] when 'better_supabase.contracts' then array['contract'] when 'better_supabase.controls' then array['control'] when 'better_supabase.compliance_policies' then array['compliance_policy'] when 'better_supabase.qualification_types' then array['qualification_type'] when 'better_supabase.risks' then array['risk'] when 'better_supabase.cases' then array['case'] when 'better_supabase.inspections' then array['inspection'] when 'better_supabase.inspection_programs' then array['inspection_program'] when 'better_supabase.inspection_findings' then array['inspection_finding'] when 'better_supabase.forms' then array['form'] when 'better_supabase.meetings' then array['meeting'] when 'better_supabase.meeting_decisions' then array['meeting_decision'] when 'better_supabase.maintenance_plans' then array['maintenance_plan'] when 'better_supabase.dam_usage_rights' then array['dam_usage_right'] when 'better_supabase.lims_samples' then array['lims_sample'] when 'better_supabase.tax_codes' then array['tax_code'] when 'better_supabase.production_orders' then array['production_order'] when 'better_supabase.work_centers' then array['work_center'] when 'better_supabase.bank_accounts' then array['bank_account'] when 'better_supabase.care_plans' then array['care_plan'] when 'better_supabase.incidents' then array['incident'] when 'better_supabase.advisories' then array['advisory'] when 'better_supabase.advisory_products' then array['advisory_product'] when 'better_supabase.vulnerabilities' then array['vulnerability'] when 'better_supabase.content_entries' then array['content_entry'] when 'better_supabase.documents' then array['document'] when 'public.customers' then array['customer'] when 'better_supabase.drive_nodes' then array['drive_node'] when 'public.organizations' then array['organization'] when 'better_supabase.applications' then array['application'] when 'public.change_requests' then array['change_request'] when 'public.projects' then array['project'] when 'public.tasks' then array['task'] else '{}'::text[] end) loop
    update "better_supabase"."medication_orders" x set "subject_id" = v_keep where x."subject_type" = v_type and x."subject_id" = v_drop;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."medications_subject_merge"(text, text, text) from public, anon, authenticated;
comment on function "better_supabase"."medications_subject_merge"(text, text, text) is 'better-supabase:subject-merge';

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."medications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read')))) or exists (select 1 from "better_supabase"."medication_orders" x where x."tenant_id" = "better_supabase"."medications"."tenant_id" and x."medication_id" = "better_supabase"."medications"."id" and (("tenant_id")::text, (x."subject_type")::text, (x."subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."medications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."medications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."medications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."medication_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read'))) and case "better_supabase"."medication_orders"."subject_type"
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id") and ("better_supabase"."medication_orders"."tenant_id" = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', "better_supabase"."medication_orders"."subject_id"))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."tenant_id" = "better_supabase"."medication_orders"."tenant_id" and (("better_supabase"."medication_orders"."tenant_id" = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', "better_supabase"."medication_orders"."subject_id")))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."id" = "better_supabase"."medication_orders"."tenant_id")
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = ("better_supabase"."medication_orders"."subject_id")::uuid and s."organization_id" = "better_supabase"."medication_orders"."tenant_id")
    else (coalesce("better_supabase"."medication_orders"."subject_type" = any(array['message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'expense_report', 'expense_line', 'donation_fund', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'form', 'tax_code', 'incident', 'content_entry', 'document', 'application']), false) = false or ("better_supabase"."medication_orders"."tenant_id", "better_supabase"."medication_orders"."subject_type") in (select t.tenant, g.type from better_supabase.tenant_ids_with('messages.read') as t(tenant) cross join unnest(array['message', 'conversation', 'channel']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('contacts.read') as t(tenant) cross join unnest(array['company', 'person']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('deals.read') as t(tenant) cross join unnest(array['deal']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('courses.read') as t(tenant) cross join unnest(array['course']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('posts.read') as t(tenant) cross join unnest(array['post']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('activities.read') as t(tenant) cross join unnest(array['activity']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('quotes.read') as t(tenant) cross join unnest(array['quote']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tasks.read') as t(tenant) cross join unnest(array['work_item', 'work_project']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('employees.read') as t(tenant) cross join unnest(array['employee']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('ledger.read') as t(tenant) cross join unnest(array['ledger_account']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('invoices.read') as t(tenant) cross join unnest(array['invoice']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('catalog.read') as t(tenant) cross join unnest(array['product', 'product_variant']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('orders.read') as t(tenant) cross join unnest(array['order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('calendar.read') as t(tenant) cross join unnest(array['calendar_event']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('bookings.read') as t(tenant) cross join unnest(array['booking']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('assets.read') as t(tenant) cross join unnest(array['asset', 'asset_location']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('leases.read') as t(tenant) cross join unnest(array['lease']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('expenses.read') as t(tenant) cross join unnest(array['expense_report', 'expense_line']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('donations.read') as t(tenant) cross join unnest(array['donation_fund']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('dispatch.read') as t(tenant) cross join unnest(array['work_order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('shipments.read') as t(tenant) cross join unnest(array['shipment']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('contracts.read') as t(tenant) cross join unnest(array['contract']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('compliance.read') as t(tenant) cross join unnest(array['control', 'compliance_policy']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('qualifications.read') as t(tenant) cross join unnest(array['qualification_type']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('risks.read') as t(tenant) cross join unnest(array['risk']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('cases.read') as t(tenant) cross join unnest(array['case']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('forms.read') as t(tenant) cross join unnest(array['form']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tax.read') as t(tenant) cross join unnest(array['tax_code']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('incidents.read') as t(tenant) cross join unnest(array['incident']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('content.read') as t(tenant) cross join unnest(array['content_entry']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('documents.read') as t(tenant) cross join unnest(array['document']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('hiring.read') as t(tenant) cross join unnest(array['application']) as g(type))) and "better_supabase"."medications_subject_readable"("better_supabase"."medication_orders"."subject_type", "better_supabase"."medication_orders"."subject_id", "better_supabase"."medication_orders"."tenant_id")
  end) or (("tenant_id")::text, ("subject_type")::text, ("subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."medication_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."medication_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."medication_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."medication_administrations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" = any(array(select better_supabase.tenant_ids_with('medications.read'))) and exists (select 1 from "better_supabase"."medication_orders" x where x."id" = "order_id" and coalesce("better_supabase"."can_subject"(x."subject_type", x."subject_id", 'read'), false))) or exists (select 1 from "better_supabase"."medication_orders" x where x."id" = "order_id" and ((x."tenant_id")::text, (x."subject_type")::text, (x."subject_id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."medication_administrations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."medication_administrations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."medication_administrations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."medications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."medication_orders"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.medications deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"medication","event_prefix":"medication","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.medication_orders deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"medication_order","event_prefix":"medication_order"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.medication_administrations deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"medication_administration","event_prefix":"medication_administration"}');

-- blocks.medications.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."upsert_medication"(tenant uuid, name text, unit text, code_system text default 'custom', code text default null, form text default null, strength text default null, high_risk boolean default false, medication_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_medication"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."upsert_medication"(uuid, text, text, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "api"."upsert_medication"(uuid, text, text, text, text, text, text, boolean, uuid) to authenticated, service_role;

create or replace function "api"."archive_medication"(medication_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_medication"($1) $$;
revoke execute on function "api"."archive_medication"(uuid) from public, anon;
grant execute on function "api"."archive_medication"(uuid) to authenticated, service_role;

create or replace function "api"."restore_medication"(medication_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_medication"($1) $$;
revoke execute on function "api"."restore_medication"(uuid) from public, anon;
grant execute on function "api"."restore_medication"(uuid) to authenticated, service_role;

create or replace function "api"."import_medication"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_medication"($1, $2) $$;
revoke execute on function "api"."import_medication"(uuid, jsonb) from public, anon;
grant execute on function "api"."import_medication"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_medications"(tenant uuid, search text default null, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_medications"($1, $2, $3) $$;
revoke execute on function "api"."list_medications"(uuid, text, boolean) from public, anon;
grant execute on function "api"."list_medications"(uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."prescribe_medication"(tenant uuid, subject_type text, subject_id text, medication_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."prescribe_medication"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."prescribe_medication"(uuid, text, text, uuid, jsonb) from public, anon;
grant execute on function "api"."prescribe_medication"(uuid, text, text, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."import_medication_orders"(tenant uuid, items jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_medication_orders"($1, $2) $$;
revoke execute on function "api"."import_medication_orders"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_medication_orders"(uuid, jsonb) to service_role;

create or replace function "api"."update_medication_order"(order_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_medication_order"($1, $2) $$;
revoke execute on function "api"."update_medication_order"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_medication_order"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."approve_medication_order"(order_id uuid, signature_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."approve_medication_order"($1, $2) $$;
revoke execute on function "api"."approve_medication_order"(uuid, uuid) from public, anon;
grant execute on function "api"."approve_medication_order"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."pause_medication_order"(order_id uuid, paused boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."pause_medication_order"($1, $2) $$;
revoke execute on function "api"."pause_medication_order"(uuid, boolean) from public, anon;
grant execute on function "api"."pause_medication_order"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."stop_medication_order"(order_id uuid, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."stop_medication_order"($1, $2) $$;
revoke execute on function "api"."stop_medication_order"(uuid, text) from public, anon;
grant execute on function "api"."stop_medication_order"(uuid, text) to authenticated, service_role;

create or replace function "api"."medication_orders_of"(subject_type text, subject_id text, include_stopped boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."medication_orders_of"($1, $2, $3) $$;
revoke execute on function "api"."medication_orders_of"(text, text, boolean) from public, anon;
grant execute on function "api"."medication_orders_of"(text, text, boolean) to authenticated, service_role;

create or replace function "api"."plan_medication_administrations"(tenant uuid, until timestamptz)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."plan_medication_administrations"($1, $2) $$;
revoke execute on function "api"."plan_medication_administrations"(uuid, timestamptz) from public, anon;
grant execute on function "api"."plan_medication_administrations"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."record_medication_administration"(administration_id uuid, status text, dose numeric default null, reason text default null, checked_by uuid default null, note text default null, signature_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_medication_administration"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."record_medication_administration"(uuid, text, numeric, text, uuid, text, uuid) from public, anon;
grant execute on function "api"."record_medication_administration"(uuid, text, numeric, text, uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."record_as_needed_administration"(order_id uuid, dose numeric default null, reason text default null, checked_by uuid default null, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_as_needed_administration"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."record_as_needed_administration"(uuid, numeric, text, uuid, text) from public, anon;
grant execute on function "api"."record_as_needed_administration"(uuid, numeric, text, uuid, text) to authenticated, service_role;

create or replace function "api"."mark_missed_medication_administrations"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."mark_missed_medication_administrations"() $$;
revoke execute on function "api"."mark_missed_medication_administrations"() from public, anon, authenticated;
grant execute on function "api"."mark_missed_medication_administrations"() to service_role;

create or replace function "api"."medication_chart"(subject_type text, subject_id text, since timestamptz default null, until timestamptz default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."medication_chart"($1, $2, $3, $4) $$;
revoke execute on function "api"."medication_chart"(text, text, timestamptz, timestamptz) from public, anon;
grant execute on function "api"."medication_chart"(text, text, timestamptz, timestamptz) to authenticated, service_role;
