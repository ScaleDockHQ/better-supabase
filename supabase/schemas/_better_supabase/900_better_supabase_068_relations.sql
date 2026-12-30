-- better-supabase module: relations
-- @bsb-block relations@1 managed
-- @bsb-hash sha256:e467e23ef1f3023f09fb96cbf249f0bc40096ca53b6c75378a972af9c6e6152a
-- Typed links between subjects (blocks, parent, relates, or your own kinds), with inverse names, cycle checks, one-target kinds, walks and rollups.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."relations" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "kind"        text        not null,
  "source_type" text        not null,
  "source_id"   text        not null,
  "target_type" text        not null,
  "target_id"   text        not null,
  "data"        jsonb       not null default '{}'::jsonb constraint bsb_relations_data_check
    check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 8192),
  "created_by"  uuid,
  "created_at"  timestamptz not null default now(),
  unique ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id"),
  constraint bsb_relations_check
    check (not ("source_type" = "target_type" and "source_id" = "target_id"))
);

create index relations_target_idx
  on "better_supabase"."relations" ("tenant_id", "target_type", "target_id", "kind");

create index relations_source_idx
  on "better_supabase"."relations" ("tenant_id", "source_type", "source_id", "kind");

create index relations_source_lookup_idx
  on "better_supabase"."relations" ("source_type", "source_id", "kind");

create index relations_target_lookup_idx
  on "better_supabase"."relations" ("target_type", "target_id", "kind");

alter table "better_supabase"."relations"
  enable row level security;

revoke all on "better_supabase"."relations" from public, anon, authenticated;

grant select on "better_supabase"."relations" to authenticated;

grant all on "better_supabase"."relations" to service_role;

create policy bsb_relations_read on "better_supabase"."relations"
  for select
  to authenticated
  using (("kind"
    not in ('represents') and "tenant_id" =
    any(array(select better_supabase.tenant_ids_with('relations.read')))) or
    ("kind" in ('represents') and "tenant_id" = any(array(select
    better_supabase.tenant_ids_with('contacts.read')))));

-- Links two subjects. An inverse name (blocked_by) stores the link from the
-- other end. Acyclic kinds take an advisory lock per tenant and kind, then
-- refuse a link whose target already reaches its source.

create or replace function "better_supabase"."link" (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  data        jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
$$;

revoke execute
  on function "better_supabase"."link"(uuid, text, text, text, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."link"(uuid, text, text, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."unlink" (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
$$;

revoke execute
  on function "better_supabase"."unlink"(uuid, text, text, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."unlink"(uuid, text, text, text, text, text)
  to authenticated, service_role;

-- A subject's links in both directions, each named from the subject's side.
create or replace function "better_supabase"."relations_of" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  kind         text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', e.id, 'kind', n.seen, 'direction', e.direction,
    'type', e.other_type, 'subjectId', e.other_id,
    'data', e.data, 'createdAt', e.created_at
  ) order by n.seen, e.created_at, e.id), '[]'::jsonb)
  from (
    select r."id" as id, r."kind" as canonical, 'out' as direction,
      r."target_type" as other_type, r."target_id" as other_id, r."data" as data, r."created_at" as created_at
    from "better_supabase"."relations" r
    where r."tenant_id" = relations_of.tenant and r."source_type" = relations_of.subject_type and r."source_id" = relations_of.subject_id
    union all
    select r."id", r."kind", 'in', r."source_type", r."source_id", r."data", r."created_at"
    from "better_supabase"."relations" r
    where r."tenant_id" = relations_of.tenant and r."target_type" = relations_of.subject_type and r."target_id" = relations_of.subject_id
  ) e
  cross join lateral (
    select case when e.direction = 'in' and not k.both_ways then k.opposite else k.canonical end as seen
    from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite)
    where k.name = e.canonical
  ) n
  where relations_of.kind is null or n.seen = relations_of.kind
$$;

revoke execute
  on function "better_supabase"."relations_of"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."relations_of"(uuid, text, text, text)
  to authenticated, service_role;

-- Every link of one kind in a tenant, for a Gantt chart or a tree.
create or replace function "better_supabase"."relations_by_kind" (
  tenant uuid,
  kind   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', r."id", 'kind', r."kind",
    'sourceType', r."source_type", 'sourceId', r."source_id",
    'targetType', r."target_type", 'targetId', r."target_id",
    'data', r."data"
  ) order by r."created_at", r."id"), '[]'::jsonb)
  from (
    select * from "better_supabase"."relations" r
    where r."tenant_id" = relations_by_kind.tenant
      and r."kind" = (select k.canonical from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = relations_by_kind.kind)
    order by r."created_at", r."id"
    limit 10000
  ) r
$$;

revoke execute on function "better_supabase"."relations_by_kind"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."relations_by_kind"(uuid, text)
  to authenticated, service_role;

-- Every record a subject reaches through links of one kind, with its depth.
-- up follows source to target (a parent's parents); down follows target to source.
create or replace function "better_supabase"."relation_walk" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  up           boolean,
  max_depth    integer
)
  RETURNS TABLE (
    type  text,
    id    text,
    depth integer
  )
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_kind text;
  v_inverted boolean;
  v_up boolean;
begin
  select k.canonical, k.inverted into v_kind, v_inverted from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = relation_walk.kind;
  if v_kind is null then
    raise exception 'unknown relation kind' using errcode = '22023', hint = 'RELATION_KIND_UNKNOWN';
  end if;
  v_up := relation_walk.up <> v_inverted;
  return query
  with recursive walk(t, i, d) as (
    select relation_walk.subject_type, relation_walk.subject_id, 0
    union
    select case when v_up then r."target_type" else r."source_type" end,
      case when v_up then r."target_id" else r."source_id" end,
      walk.d + 1
    from "better_supabase"."relations" r join walk on (
      case when v_up then r."source_type" = walk.t and r."source_id" = walk.i
      else r."target_type" = walk.t and r."target_id" = walk.i end)
    where r."tenant_id" = relation_walk.tenant and r."kind" = v_kind
      and walk.d < least(coalesce(relation_walk.max_depth, 100), 100)
  )
  select w.t, w.i, min(w.d)::integer from walk w where w.d > 0
  group by w.t, w.i
  order by min(w.d), w.t, w.i;
end;
$$;

revoke execute
  on function "better_supabase"."relation_walk"(uuid, text, text, text, boolean, integer)
  from public, anon;

grant execute
  on function "better_supabase"."relation_walk"(uuid, text, text, text, boolean, integer)
  to authenticated, service_role;

create or replace function "better_supabase"."ancestors" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('type', w.type, 'id', w.id, 'depth', w.depth) order by w.depth, w.type, w.id), '[]'::jsonb)
  from "better_supabase"."relation_walk"(ancestors.tenant, ancestors.kind, ancestors.subject_type, ancestors.subject_id, true, null) w
$$;

revoke execute on function "better_supabase"."ancestors"(uuid, text, text, text) from public, anon;

grant execute
  on function "better_supabase"."ancestors"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "better_supabase"."descendants" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('type', w.type, 'id', w.id, 'depth', w.depth) order by w.depth, w.type, w.id), '[]'::jsonb)
  from "better_supabase"."relation_walk"(descendants.tenant, descendants.kind, descendants.subject_type, descendants.subject_id, false, null) w
$$;

revoke execute on function "better_supabase"."descendants"(uuid, text, text, text) from public, anon;

grant execute
  on function "better_supabase"."descendants"(uuid, text, text, text)
  to authenticated, service_role;

-- The record of into_type an origin was already converted into: the source
-- of a created_from link whose target is the origin. Conversions call it
-- first, so converting the same deal twice returns the first quote.
create or replace function "better_supabase"."converted_into" (
  tenant      uuid,
  origin_type text,
  origin_id   text,
  into_type   text
)
  returns text
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select r."source_id"
  from "better_supabase"."relations" r
  where r."tenant_id" = converted_into.tenant
    and r."kind" = (select k.canonical from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = 'created_from')
    and r."target_type" = converted_into.origin_type and r."target_id" = converted_into.origin_id
    and r."source_type" = converted_into.into_type
  order by r."created_at", r."id"
  limit 1
$$;

revoke execute
  on function "better_supabase"."converted_into"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."converted_into"(uuid, text, text, text)
  to authenticated, service_role;

-- Aggregates a column over a subject's descendants of one type, such as the
-- sum of estimates under an epic. Runs as the caller, so the subject table's
-- policies decide which rows count. agg is count, sum, avg, min or max.
create or replace function "better_supabase"."relation_rollup" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  of_type      text,
  column_name  text,
  agg          text
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_table text;
  v_id_col text;
  v_tenant_col text;
  v_ids text[];
  v_result jsonb;
begin
  if relation_rollup.agg is null or relation_rollup.agg not in ('count', 'sum', 'avg', 'min', 'max') then
    raise exception 'agg must be count, sum, avg, min or max' using errcode = '22023', hint = 'RELATION_ROLLUP_INVALID';
  end if;
  if relation_rollup.agg <> 'count' and relation_rollup.column_name is null then
    raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'RELATION_ROLLUP_INVALID';
  end if;
  case relation_rollup.of_type
    when 'message' then v_table := '"better_supabase"."messages"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'conversation' then v_table := '"better_supabase"."conversations"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'channel' then v_table := '"better_supabase"."channels"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'company' then v_table := '"better_supabase"."companies"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'person' then v_table := '"better_supabase"."people"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'deal' then v_table := '"better_supabase"."deals"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'course' then v_table := '"better_supabase"."courses"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'post' then v_table := '"better_supabase"."posts"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'activity' then v_table := '"better_supabase"."activities"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'quote' then v_table := '"better_supabase"."quotes"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'work_item' then v_table := '"better_supabase"."work_items"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'work_project' then v_table := '"better_supabase"."work_projects"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'employee' then v_table := '"better_supabase"."employees"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'ledger_account' then v_table := '"better_supabase"."ledger_accounts"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'invoice' then v_table := '"better_supabase"."invoices"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'product' then v_table := '"better_supabase"."products"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'product_variant' then v_table := '"better_supabase"."product_variants"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'rfq' then v_table := '"better_supabase"."rfqs"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'till' then v_table := '"better_supabase"."tills"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'order' then v_table := '"better_supabase"."orders"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'calendar_event' then v_table := '"better_supabase"."calendar_events"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'booking' then v_table := '"better_supabase"."bookings"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'asset' then v_table := '"better_supabase"."assets"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'asset_location' then v_table := '"better_supabase"."asset_locations"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'lease' then v_table := '"better_supabase"."leases"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'rental' then v_table := '"better_supabase"."rentals"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'financing_agreement' then v_table := '"better_supabase"."financing_agreements"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'subscription' then v_table := '"better_supabase"."subscriptions"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'value_wallet' then v_table := '"better_supabase"."value_wallets"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'custom_object_record' then v_table := '"better_supabase"."custom_object_records"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'expense_report' then v_table := '"better_supabase"."expense_reports"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'expense_line' then v_table := '"better_supabase"."expense_lines"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'donation_fund' then v_table := '"better_supabase"."donation_funds"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'warranty_claim' then v_table := '"better_supabase"."warranty_claims"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'work_order' then v_table := '"better_supabase"."work_orders"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'shipment' then v_table := '"better_supabase"."shipments"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'contract' then v_table := '"better_supabase"."contracts"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'control' then v_table := '"better_supabase"."controls"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'compliance_policy' then v_table := '"better_supabase"."compliance_policies"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'qualification_type' then v_table := '"better_supabase"."qualification_types"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'risk' then v_table := '"better_supabase"."risks"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'case' then v_table := '"better_supabase"."cases"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'inspection' then v_table := '"better_supabase"."inspections"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'inspection_program' then v_table := '"better_supabase"."inspection_programs"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'inspection_finding' then v_table := '"better_supabase"."inspection_findings"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'form' then v_table := '"better_supabase"."forms"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'meeting' then v_table := '"better_supabase"."meetings"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'meeting_decision' then v_table := '"better_supabase"."meeting_decisions"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'maintenance_plan' then v_table := '"better_supabase"."maintenance_plans"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'dam_usage_right' then v_table := '"better_supabase"."dam_usage_rights"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'lims_sample' then v_table := '"better_supabase"."lims_samples"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'tax_code' then v_table := '"better_supabase"."tax_codes"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'production_order' then v_table := '"better_supabase"."production_orders"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'work_center' then v_table := '"better_supabase"."work_centers"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'bank_account' then v_table := '"better_supabase"."bank_accounts"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'care_plan' then v_table := '"better_supabase"."care_plans"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'incident' then v_table := '"better_supabase"."incidents"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'advisory' then v_table := '"better_supabase"."advisories"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'advisory_product' then v_table := '"better_supabase"."advisory_products"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'vulnerability' then v_table := '"better_supabase"."vulnerabilities"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'content_entry' then v_table := '"better_supabase"."content_entries"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'document' then v_table := '"better_supabase"."documents"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'customer' then v_table := '"public"."customers"'; v_id_col := 'id'; v_tenant_col := 'organization_id';
    when 'drive_node' then v_table := '"better_supabase"."drive_nodes"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'organization' then v_table := '"public"."organizations"'; v_id_col := 'id'; v_tenant_col := 'id';
    when 'application' then v_table := '"better_supabase"."applications"'; v_id_col := 'id'; v_tenant_col := 'tenant_id';
    when 'change_request' then v_table := '"public"."change_requests"'; v_id_col := 'id'; v_tenant_col := 'organization_id';
    when 'project' then v_table := '"public"."projects"'; v_id_col := 'id'; v_tenant_col := 'organization_id';
    when 'task' then v_table := '"public"."tasks"'; v_id_col := 'id'; v_tenant_col := 'organization_id';
    else null;
  end case;
  if v_table is null then
    raise exception 'this subject type has no table' using errcode = '22023', hint = 'RELATION_SUBJECT_UNKNOWN';
  end if;
  select array_agg(w.id) into v_ids
  from "better_supabase"."relation_walk"(relation_rollup.tenant, relation_rollup.kind, relation_rollup.subject_type, relation_rollup.subject_id, false, null) w
  where w.type = relation_rollup.of_type;
  execute format(
    'select to_jsonb(%s) from %s s where s.%I::text = any ($1)%s',
    case when relation_rollup.agg = 'count' and relation_rollup.column_name is null then 'count(*)'
      else format('%s(s.%I)', relation_rollup.agg, relation_rollup.column_name) end,
    v_table,
    v_id_col,
    case when v_tenant_col is null then '' else format(' and s.%I = $2', v_tenant_col) end
  ) into v_result using coalesce(v_ids, '{}'::text[]), relation_rollup.tenant;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."relation_rollup"(uuid, text, text, text, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."relation_rollup"(uuid, text, text, text, text, text, text)
  to authenticated, service_role;

-- on with cascade: deleting a subject row deletes its relations rows.
create or replace function "better_supabase"."relations_subject_deleted_product"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'product';
  v_id text := old."id"::text;
  v_tenant text := old."tenant_id"::text;
begin
  if v_tenant is null then
    delete from "better_supabase"."relations" x
  where ((x."source_type" = v_type and x."source_id" = v_id)
     or (x."target_type" = v_type and x."target_id" = v_id));
  else
    delete from "better_supabase"."relations" x
  where ((x."source_type" = v_type and x."source_id" = v_id)
     or (x."target_type" = v_type and x."target_id" = v_id)) and x."tenant_id" = v_tenant::uuid;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."relations_subject_deleted_product"()
  from public, anon, authenticated;

create trigger "bsb_relations_product_cascade"
  after delete on "better_supabase"."products"
  for each row
  execute function "better_supabase"."relations_subject_deleted_product"();

create or replace function "better_supabase"."relations_subject_deleted_product_variant"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'product_variant';
  v_id text := old."id"::text;
  v_tenant text := old."tenant_id"::text;
begin
  if v_tenant is null then
    delete from "better_supabase"."relations" x
  where ((x."source_type" = v_type and x."source_id" = v_id)
     or (x."target_type" = v_type and x."target_id" = v_id));
  else
    delete from "better_supabase"."relations" x
  where ((x."source_type" = v_type and x."source_id" = v_id)
     or (x."target_type" = v_type and x."target_id" = v_id)) and x."tenant_id" = v_tenant::uuid;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."relations_subject_deleted_product_variant"()
  from public, anon, authenticated;

create trigger "bsb_relations_product_variant_cascade"
  after delete on "better_supabase"."product_variants"
  for each row
  execute function "better_supabase"."relations_subject_deleted_product_variant"();

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."relations_subject_merge" (
  subject_table text,
  keep          text,
  drop          text
)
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
    declare
      v_row record;
      v_st text; v_si text; v_tt text; v_ti text;
    begin
      for v_row in
        select x."id" as id, x."tenant_id"::text as tenant, x."kind" as kind, x."source_type" as st, x."source_id" as si, x."target_type" as tt, x."target_id" as ti
        from "better_supabase"."relations" x
        where (x."source_type" = v_type and x."source_id" = v_drop) or (x."target_type" = v_type and x."target_id" = v_drop)
        for update
      loop
        v_st := v_row.st; v_tt := v_row.tt;
        v_si := case when v_row.st = v_type and v_row.si = v_drop then v_keep else v_row.si end;
        v_ti := case when v_row.tt = v_type and v_row.ti = v_drop then v_keep else v_row.ti end;
        if v_row.kind in ('relates') and (v_st, v_si) > (v_tt, v_ti) then
          select v_tt, v_ti, v_st, v_si into v_st, v_si, v_tt, v_ti;
        end if;
        if (v_st = v_tt and v_si = v_ti) or exists (
          select 1 from "better_supabase"."relations" y
          where y."id" <> v_row.id and y."tenant_id"::text = v_row.tenant and y."kind" = v_row.kind
            and y."source_type" = v_st and y."source_id" = v_si and y."target_type" = v_tt and y."target_id" = v_ti
        ) then
          delete from "better_supabase"."relations" y where y."id" = v_row.id;
        else
          update "better_supabase"."relations" y set "source_type" = v_st, "source_id" = v_si, "target_type" = v_tt, "target_id" = v_ti
          where y."id" = v_row.id;
        end if;
      end loop;
    end;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."relations_subject_merge"(text, text, text)
  from public, anon, authenticated;

comment on function "better_supabase"."relations_subject_merge"(text, text, text) is
  'better-supabase:subject-merge';

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."relations"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('relations.read'))))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('contacts.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."relations"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."relations"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."relations"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What relations declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_relations"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"relations","level":3,"operations":{"read":"relations.read","manage":"relations.manage"},"tables":[
  {"name":"better_supabase.relations","table":"\"better_supabase\".\"relations\"","tenant":"tenant_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_relations"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_relations"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.relations deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"relation","event_prefix":"relation"}');

-- blocks.relations.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."link" (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  data        jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."link"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute on function "api"."link"(uuid, text, text, text, text, text, jsonb) from public, anon;

grant execute
  on function "api"."link"(uuid, text, text, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."unlink" (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."unlink"($1, $2, $3, $4, $5, $6) $$;

revoke execute on function "api"."unlink"(uuid, text, text, text, text, text) from public, anon;

grant execute
  on function "api"."unlink"(uuid, text, text, text, text, text)
  to authenticated, service_role;

create or replace function "api"."relations_of" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  kind         text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."relations_of"($1, $2, $3, $4) $$;

revoke execute on function "api"."relations_of"(uuid, text, text, text) from public, anon;

grant execute
  on function "api"."relations_of"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "api"."relations_by_kind" (
  tenant uuid,
  kind   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."relations_by_kind"($1, $2) $$;

revoke execute on function "api"."relations_by_kind"(uuid, text) from public, anon;

grant execute on function "api"."relations_by_kind"(uuid, text) to authenticated, service_role;

create or replace function "api"."relation_walk" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  up           boolean,
  max_depth    integer
)
  RETURNS TABLE (
    type  text,
    id    text,
    depth integer
  )
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select * from "better_supabase"."relation_walk"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."relation_walk"(uuid, text, text, text, boolean, integer)
  from public, anon;

grant execute
  on function "api"."relation_walk"(uuid, text, text, text, boolean, integer)
  to authenticated, service_role;

create or replace function "api"."ancestors" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ancestors"($1, $2, $3, $4) $$;

revoke execute on function "api"."ancestors"(uuid, text, text, text) from public, anon;

grant execute on function "api"."ancestors"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."descendants" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."descendants"($1, $2, $3, $4) $$;

revoke execute on function "api"."descendants"(uuid, text, text, text) from public, anon;

grant execute on function "api"."descendants"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."converted_into" (
  tenant      uuid,
  origin_type text,
  origin_id   text,
  into_type   text
)
  returns text
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."converted_into"($1, $2, $3, $4) $$;

revoke execute on function "api"."converted_into"(uuid, text, text, text) from public, anon;

grant execute
  on function "api"."converted_into"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "api"."relation_rollup" (
  tenant       uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  of_type      text,
  column_name  text,
  agg          text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."relation_rollup"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute
  on function "api"."relation_rollup"(uuid, text, text, text, text, text, text)
  from public, anon;

grant execute
  on function "api"."relation_rollup"(uuid, text, text, text, text, text, text)
  to authenticated, service_role;
