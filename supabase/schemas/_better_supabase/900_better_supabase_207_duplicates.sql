-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:2eab1124a3e5acad21c2b0c893d13bdc0e7fbf94b5cd6c17d43e2108ad7b9f4f
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "better_supabase"."duplicate_candidates" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null,
  "record_a"     text        not null,
  "record_b"     text        not null,
  "reasons"      text[]      not null,
  "status"       text        not null default 'open'
    constraint bsb_duplicate_candidates_status_check
    check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by"   uuid,
  "decided_at"   timestamptz,
  "created_at"   timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("tenant_id", "subject_type", "record_a", "record_b")
);

create index "duplicate_candidates_status_idx"
  on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "status");

alter table "better_supabase"."duplicate_candidates"
  enable row level security;

revoke all on "better_supabase"."duplicate_candidates" from public, anon, authenticated;

grant select on "better_supabase"."duplicate_candidates" to authenticated;

grant all on "better_supabase"."duplicate_candidates" to service_role;

create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "better_supabase"."duplicate_merges" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null,
  "survivor_id"  text        not null,
  "merged_id"    text        not null,
  "snapshot"     jsonb       not null,
  "merged_by"    uuid        default auth.uid(),
  "merged_at"    timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "merged_id")
);

create index "duplicate_merges_survivor_idx"
  on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");

alter table "better_supabase"."duplicate_merges"
  enable row level security;

revoke all on "better_supabase"."duplicate_merges" from public, anon, authenticated;

grant all on "better_supabase"."duplicate_merges" to service_role;

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."duplicates_subject_merge" (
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
    -- A merge elsewhere folds drop into keep: pairs that name drop are stale, and
    -- redirects that pointed at drop now point at keep.
    update "better_supabase"."duplicate_candidates" x set "status" = 'stale'
    where x."subject_type" = v_type and x."status" = 'open'
      and (x."record_a" = v_drop or x."record_b" = v_drop);
    update "better_supabase"."duplicate_merges" x set "survivor_id" = v_keep
    where x."subject_type" = v_type and x."survivor_id" = v_drop;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."duplicates_subject_merge"(text, text, text)
  from public, anon, authenticated;

comment on function "better_supabase"."duplicates_subject_merge"(text, text, text) is
  'better-supabase:subject-merge';

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates" (
  tenant       uuid,
  subject_type text    default null,
  max_pairs    integer default 1000
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in ('message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'rfq', 'till', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'rental', 'financing_agreement', 'subscription', 'value_wallet', 'custom_object_record', 'expense_report', 'expense_line', 'donation_fund', 'warranty_claim', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'inspection', 'inspection_program', 'inspection_finding', 'form', 'meeting', 'meeting_decision', 'maintenance_plan', 'dam_usage_right', 'lims_sample', 'tax_code', 'production_order', 'work_center', 'bank_account', 'care_plan', 'incident', 'advisory', 'advisory_product', 'vulnerability', 'content_entry', 'document', 'customer', 'drive_node', 'organization', 'application', 'change_request', 'project', 'task') then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array['message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'rfq', 'till', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'rental', 'financing_agreement', 'subscription', 'value_wallet', 'custom_object_record', 'expense_report', 'expense_line', 'donation_fund', 'warranty_claim', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'inspection', 'inspection_program', 'inspection_finding', 'form', 'meeting', 'meeting_decision', 'maintenance_plan', 'dam_usage_right', 'lims_sample', 'tax_code', 'production_order', 'work_center', 'bank_account', 'care_plan', 'incident', 'advisory', 'advisory_product', 'vulnerability', 'content_entry', 'document', 'customer', 'drive_node', 'organization', 'application', 'change_request', 'project', 'task']::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;

revoke execute
  on function "better_supabase"."scan_duplicates"(uuid, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."scan_duplicates"(uuid, text, integer)
  to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates" (
  tenant       uuid,
  subject_type text    default null,
  status       text    default 'open',
  page_size    integer default 50,
  cursor       text    default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (case y."subject_type"
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (y."record_a")::uuid and s."organization_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant and (coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (y."record_a")::uuid and s."id" = list_duplicate_candidates.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (y."record_a")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (y."record_a")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (y."record_a")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (y."record_a")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    else false
  end and case y."subject_type"
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (y."record_b")::uuid and s."organization_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant and (coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (y."record_b")::uuid and s."id" = list_duplicate_candidates.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (y."record_b")::uuid and s."tenant_id" = list_duplicate_candidates.tenant) and coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (y."record_b")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (y."record_b")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (y."record_b")::uuid and s."organization_id" = list_duplicate_candidates.tenant)
    else false
  end))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;

revoke execute
  on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text)
  from public, anon;

grant execute
  on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text)
  to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate" (
  candidate_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event('duplicate_candidate.rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."record_a", 'candidateId', v_row."id", 'otherId', v_row."record_b"), 'duplicate-candidates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/duplicates');
  perform better_supabase.audit_event(
    event_type => 'duplicate_candidate.rejected',
    category => 'data',
    target_type => 'duplicate_candidate',
    record_id => v_row."id"::text,
    summary => 'dismissed the duplicate candidate ' || v_row."record_a" || ' and ' || v_row."record_b",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."record_a", 'candidateId', v_row."id", 'otherId', v_row."record_b")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;

revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;

grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates" (
  tenant       uuid,
  subject_type text,
  keep         text,
  drop         text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in ('message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'rfq', 'till', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'rental', 'financing_agreement', 'subscription', 'value_wallet', 'custom_object_record', 'expense_report', 'expense_line', 'donation_fund', 'warranty_claim', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'inspection', 'inspection_program', 'inspection_finding', 'form', 'meeting', 'meeting_decision', 'maintenance_plan', 'dam_usage_right', 'lims_sample', 'tax_code', 'production_order', 'work_center', 'bank_account', 'care_plan', 'incident', 'advisory', 'advisory_product', 'vulnerability', 'content_entry', 'document', 'customer', 'drive_node', 'organization', 'application', 'change_request', 'project', 'task') then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (case merge_duplicates.subject_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant and (coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (merge_duplicates.keep)::uuid and s."id" = merge_duplicates.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant)
    else false
  end and case merge_duplicates.subject_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant and (coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (merge_duplicates.drop)::uuid and s."id" = merge_duplicates.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant) and coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant)
    else false
  end)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  if merge_duplicates.subject_type = 'message' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."messages" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."messages" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.messages', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."messages" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'conversation' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."conversations" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."conversations" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.conversations', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."conversations" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'channel' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."channels" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."channels" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.channels', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."channels" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'company' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."companies" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."companies" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.companies', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."companies" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'person' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."people" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."people" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.people', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."people" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'deal' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."deals" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."deals" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.deals', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."deals" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'course' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."courses" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."courses" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.courses', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."courses" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'post' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."posts" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."posts" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.posts', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."posts" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'activity' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."activities" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."activities" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.activities', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."activities" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'quote' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."quotes" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."quotes" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.quotes', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."quotes" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'work_item' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."work_items" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."work_items" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.work_items', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."work_items" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'work_project' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."work_projects" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."work_projects" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.work_projects', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."work_projects" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'employee' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."employees" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."employees" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.employees', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."employees" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'ledger_account' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."ledger_accounts" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."ledger_accounts" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.ledger_accounts', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."ledger_accounts" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'invoice' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."invoices" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."invoices" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.invoices', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."invoices" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'product' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."products" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."products" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.products', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."products" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'product_variant' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."product_variants" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."product_variants" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.product_variants', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."product_variants" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'rfq' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."rfqs" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."rfqs" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.rfqs', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."rfqs" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'till' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."tills" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."tills" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.tills', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."tills" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'order' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."orders" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."orders" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.orders', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."orders" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'calendar_event' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."calendar_events" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."calendar_events" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.calendar_events', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."calendar_events" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'booking' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."bookings" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."bookings" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.bookings', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."bookings" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'asset' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."assets" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."assets" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.assets', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."assets" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'asset_location' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."asset_locations" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."asset_locations" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.asset_locations', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."asset_locations" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'lease' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."leases" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."leases" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.leases', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."leases" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'rental' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."rentals" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."rentals" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.rentals', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."rentals" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'financing_agreement' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."financing_agreements" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."financing_agreements" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.financing_agreements', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."financing_agreements" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'subscription' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."subscriptions" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."subscriptions" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.subscriptions', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."subscriptions" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'value_wallet' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."value_wallets" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."value_wallets" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.value_wallets', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."value_wallets" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'custom_object_record' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."custom_object_records" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."custom_object_records" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.custom_object_records', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."custom_object_records" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'expense_report' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."expense_reports" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."expense_reports" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.expense_reports', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."expense_reports" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'expense_line' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."expense_lines" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."expense_lines" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.expense_lines', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."expense_lines" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'donation_fund' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."donation_funds" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."donation_funds" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.donation_funds', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."donation_funds" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'warranty_claim' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."warranty_claims" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."warranty_claims" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.warranty_claims', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."warranty_claims" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'work_order' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."work_orders" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."work_orders" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.work_orders', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."work_orders" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'shipment' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."shipments" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."shipments" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.shipments', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."shipments" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'contract' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."contracts" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."contracts" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.contracts', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."contracts" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'control' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."controls" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."controls" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.controls', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."controls" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'compliance_policy' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."compliance_policies" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."compliance_policies" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.compliance_policies', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."compliance_policies" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'qualification_type' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."qualification_types" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."qualification_types" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.qualification_types', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."qualification_types" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'risk' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."risks" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."risks" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.risks', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."risks" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'case' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."cases" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."cases" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.cases', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."cases" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'inspection' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."inspections" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."inspections" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.inspections', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."inspections" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'inspection_program' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."inspection_programs" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."inspection_programs" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.inspection_programs', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."inspection_programs" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'inspection_finding' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."inspection_findings" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."inspection_findings" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.inspection_findings', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."inspection_findings" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'form' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."forms" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."forms" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.forms', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."forms" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'meeting' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."meetings" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."meetings" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.meetings', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."meetings" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'meeting_decision' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."meeting_decisions" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."meeting_decisions" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.meeting_decisions', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."meeting_decisions" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'maintenance_plan' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."maintenance_plans" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."maintenance_plans" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.maintenance_plans', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."maintenance_plans" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'dam_usage_right' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."dam_usage_rights" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."dam_usage_rights" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.dam_usage_rights', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."dam_usage_rights" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'lims_sample' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."lims_samples" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."lims_samples" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.lims_samples', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."lims_samples" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'tax_code' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."tax_codes" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."tax_codes" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.tax_codes', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."tax_codes" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'production_order' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."production_orders" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."production_orders" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.production_orders', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."production_orders" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'work_center' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."work_centers" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."work_centers" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.work_centers', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."work_centers" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'bank_account' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."bank_accounts" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."bank_accounts" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.bank_accounts', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."bank_accounts" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'care_plan' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."care_plans" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."care_plans" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.care_plans', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."care_plans" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'incident' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."incidents" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."incidents" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.incidents', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."incidents" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'advisory' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."advisories" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."advisories" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.advisories', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."advisories" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'advisory_product' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."advisory_products" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."advisory_products" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.advisory_products', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."advisory_products" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'vulnerability' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."vulnerabilities" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."vulnerabilities" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.vulnerabilities', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."vulnerabilities" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'content_entry' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."content_entries" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."content_entries" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.content_entries', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."content_entries" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'document' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."documents" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."documents" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.documents', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."documents" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'customer' then
    select to_jsonb(s) into v_snapshot from "public"."customers" s
      where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "public"."customers" s
      where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('public.customers', merge_duplicates.keep, merge_duplicates.drop);
    delete from "public"."customers" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'drive_node' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."drive_nodes" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."drive_nodes" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.drive_nodes', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."drive_nodes" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'organization' then
    select to_jsonb(s) into v_snapshot from "public"."organizations" s
      where s."id" = (merge_duplicates.drop)::uuid and s."id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "public"."organizations" s
      where s."id" = (merge_duplicates.keep)::uuid and s."id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('public.organizations', merge_duplicates.keep, merge_duplicates.drop);
    delete from "public"."organizations" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'application' then
    select to_jsonb(s) into v_snapshot from "better_supabase"."applications" s
      where s."id" = (merge_duplicates.drop)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "better_supabase"."applications" s
      where s."id" = (merge_duplicates.keep)::uuid and s."tenant_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('better_supabase.applications', merge_duplicates.keep, merge_duplicates.drop);
    delete from "better_supabase"."applications" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'change_request' then
    select to_jsonb(s) into v_snapshot from "public"."change_requests" s
      where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "public"."change_requests" s
      where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('public.change_requests', merge_duplicates.keep, merge_duplicates.drop);
    delete from "public"."change_requests" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'project' then
    select to_jsonb(s) into v_snapshot from "public"."projects" s
      where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "public"."projects" s
      where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('public.projects', merge_duplicates.keep, merge_duplicates.drop);
    delete from "public"."projects" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  if merge_duplicates.subject_type = 'task' then
    select to_jsonb(s) into v_snapshot from "public"."tasks" s
      where s."id" = (merge_duplicates.drop)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if v_snapshot is null then
      raise exception 'the record to merge away doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform 1 from "public"."tasks" s
      where s."id" = (merge_duplicates.keep)::uuid and s."organization_id" = merge_duplicates.tenant for update;
    if not found then
      raise exception 'the record to keep doesn''t exist' using errcode = 'P0002', hint = 'DUPLICATE_RECORD_NOT_FOUND';
    end if;
    perform better_supabase.merge_subject_refs('public.tasks', merge_duplicates.keep, merge_duplicates.drop);
    delete from "public"."tasks" s where s."id" = (merge_duplicates.drop)::uuid;
  end if;
  insert into "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  perform "better_supabase".emit_event('duplicate_merge.created', jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id"), 'duplicate-merges/' || v_merge."id"::text, (v_merge."tenant_id")::text, null, 'better-supabase/duplicates');
  perform "better_supabase".emit_event('subject.merged', jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id"), 'duplicate-merges/' || v_merge."id"::text, (v_merge."tenant_id")::text, null, 'better-supabase/duplicates');
  perform better_supabase.audit_event(
    event_type => 'subject.merged',
    category => 'data',
    target_type => 'duplicate_merge',
    record_id => v_merge."id"::text,
    summary => 'merged ' || v_merge."subject_type" || ' ' || v_merge."merged_id" || ' into ' || v_merge."survivor_id",
    tenant => (v_merge."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;

revoke execute
  on function "better_supabase"."merge_duplicates"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."merge_duplicates"(uuid, text, text, text)
  to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate" (
  candidate_id uuid,
  keep         text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;

revoke execute
  on function "better_supabase"."merge_duplicate_candidate"(uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."merge_duplicate_candidate"(uuid, text)
  to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record" (
  tenant       uuid,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;

revoke execute
  on function "better_supabase"."resolve_merged_record"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."resolve_merged_record"(uuid, text, text)
  to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges" (
  tenant       uuid,
  subject_type text    default null,
  page_size    integer default 50,
  cursor       text    default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;

revoke execute
  on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text)
  from public, anon;

grant execute
  on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"},"tables":[
  {"name":"better_supabase.duplicate_candidates","table":"\"better_supabase\".\"duplicate_candidates\"","tenant":"tenant_id"},
  {"name":"better_supabase.duplicate_merges","table":"\"better_supabase\".\"duplicate_merges\"","tenant":"tenant_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_duplicates"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.duplicate_candidates deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"duplicate_candidate","event_prefix":"duplicate_candidate"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.duplicate_merges deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"duplicate_merge","event_prefix":"duplicate_merge"}');

-- blocks.duplicates.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."scan_duplicates" (
  tenant       uuid,
  subject_type text    default null,
  max_pairs    integer default 1000
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."scan_duplicates"($1, $2, $3) $$;

revoke execute on function "api"."scan_duplicates"(uuid, text, integer) from public, anon;

grant execute
  on function "api"."scan_duplicates"(uuid, text, integer)
  to authenticated, service_role;

create or replace function "api"."list_duplicate_candidates" (
  tenant       uuid,
  subject_type text    default null,
  status       text    default 'open',
  page_size    integer default 50,
  cursor       text    default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_duplicate_candidates"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."list_duplicate_candidates"(uuid, text, text, integer, text)
  from public, anon;

grant execute
  on function "api"."list_duplicate_candidates"(uuid, text, text, integer, text)
  to authenticated, service_role;

create or replace function "api"."dismiss_duplicate" (
  candidate_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."dismiss_duplicate"($1) $$;

revoke execute on function "api"."dismiss_duplicate"(uuid) from public, anon;

grant execute on function "api"."dismiss_duplicate"(uuid) to authenticated, service_role;

create or replace function "api"."merge_duplicates" (
  tenant       uuid,
  subject_type text,
  keep         text,
  drop         text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."merge_duplicates"($1, $2, $3, $4) $$;

revoke execute on function "api"."merge_duplicates"(uuid, text, text, text) from public, anon;

grant execute
  on function "api"."merge_duplicates"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "api"."merge_duplicate_candidate" (
  candidate_id uuid,
  keep         text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."merge_duplicate_candidate"($1, $2) $$;

revoke execute on function "api"."merge_duplicate_candidate"(uuid, text) from public, anon;

grant execute
  on function "api"."merge_duplicate_candidate"(uuid, text)
  to authenticated, service_role;

create or replace function "api"."resolve_merged_record" (
  tenant       uuid,
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."resolve_merged_record"($1, $2, $3) $$;

revoke execute on function "api"."resolve_merged_record"(uuid, text, text) from public, anon;

grant execute
  on function "api"."resolve_merged_record"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."list_duplicate_merges" (
  tenant       uuid,
  subject_type text    default null,
  page_size    integer default 50,
  cursor       text    default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_duplicate_merges"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."list_duplicate_merges"(uuid, text, integer, text)
  from public, anon;

grant execute
  on function "api"."list_duplicate_merges"(uuid, text, integer, text)
  to authenticated, service_role;
