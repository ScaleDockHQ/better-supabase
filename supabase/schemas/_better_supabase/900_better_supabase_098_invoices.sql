-- better-supabase module: invoices
-- @bsb-block invoices@8 managed
-- @bsb-hash sha256:04fc7b16c1c6d02e9dbb34ed919fd68c8d9934a217025ea225bf5b134d07f995
-- Invoices an organization sends its own customers and bills from its suppliers: drafts with lines, a gapless number per direction on issue, payments, credit notes, void and write-off, overdue and aging per currency, credit limits, the three-way match of a purchase bill, party payments split over invoices with the rest kept as credit, dunning levels, and invoices from accepted quotes.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Invoices an organization sends its own customers and the bills its
-- suppliers send it: drafts with lines, a number on issue, payments, credit
-- notes, void and write-off, aging and the three-way match of a bill.

create table "better_supabase"."invoices" (
  "id"                    uuid        primary key default gen_random_uuid(),
  "tenant_id"             uuid        not null,
  "kind"                  text        not null default 'invoice' constraint bsb_invoices_kind_check
    check ("kind" in ('invoice', 'credit_note')),
  "number"                bigint,
  "identifier"            text,
  "original_id"           uuid        references "better_supabase"."invoices" ("id")
    on delete no action,
  "title"                 text        not null constraint bsb_invoices_title_check
    check (length("title") >= 1 and length("title") <= 300),
  "company_type"          text,
  "company_id"            text,
  "contact_type"          text,
  "contact_id"            text,
  "currency"              char(3)     not null constraint bsb_invoices_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "status"                text        not null default 'draft' constraint bsb_invoices_status_check
    check ("status" in ('draft', 'issued', 'partially_paid', 'paid', 'void', 'uncollectible')),
  "terms_days"            integer     not null default 30 constraint bsb_invoices_terms_days_check
    check ("terms_days" >= 0),
  "issued_on"             date,
  "supplied_on"           date,
  "due_on"                date,
  "paid_total"            bigint      not null default 0,
  "credited_total"        bigint      not null default 0,
  "paid_at"               timestamptz,
  "voided_at"             timestamptz,
  "void_reason"           text,
  "note"                  text,
  "origin_type"           text,
  "origin_id"             text,
  "deposit_bps"           integer     constraint bsb_invoices_deposit_bps_check
    check ("deposit_bps" > 0 and "deposit_bps" < 10000),
  "prices_include_tax"    boolean     not null default false,
  "direction"             text        not null default 'sales'
    constraint bsb_invoices_direction_check check ("direction" in ('sales', 'purchase')),
  "supplier_reference"    text        constraint bsb_invoices_supplier_reference_check
    check (length("supplier_reference") <= 200),
  "buyer_reference"       text        constraint bsb_invoices_buyer_reference_check
    check (length("buyer_reference") >= 1 and length("buyer_reference") <= 200),
  "order_reference"       text        constraint bsb_invoices_order_reference_check
    check (length("order_reference") >= 1 and length("order_reference") <= 200),
  "purchase_order_id"     uuid,
  "dimensions"            jsonb       not null default '{}'::jsonb
    constraint bsb_invoices_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  "dunning_level"         integer     not null default 0,
  "dunning_at"            timestamptz,
  "dunning_paused_until"  date,
  "buyer"                 jsonb,
  "payment_terms_id"      uuid,
  "discount_due_on"       date,
  "discount_amount_early" bigint      constraint bsb_invoices_discount_amount_early_check
    check ("discount_amount_early" >= 0),
  "collection_status"     text        constraint bsb_invoices_collection_status_check
    check ("collection_status" in ('handed_over')),
  "collection_agency_id"  text,
  "collection_handed_at"  timestamptz,
  "approval_id"           uuid,
  "submitted_at"          timestamptz,
  "submitted_by"          uuid,
  "submitted_issued_on"   date,
  "submitted_due_on"      date,
  "rejection_reason"      text        constraint bsb_invoices_rejection_reason_check
    check (length("rejection_reason") <= 2000),
  "created_by"            uuid,
  "created_at"            timestamptz not null default now(),
  "updated_at"            timestamptz not null default now(),
  "list_total"            bigint      not null default 0,
  "discount_total"        bigint      not null default 0,
  "subtotal"              bigint      not null default 0,
  "tax_total"             bigint      not null default 0,
  "total"                 bigint      not null default 0,
  constraint bsb_invoices_check check (("kind" = 'credit_note') = ("original_id" is not null)),
  constraint bsb_invoices_check1 check ("status" <> 'draft' or "number" is null),
  constraint bsb_invoices_check2 check ("status" in ('draft', 'void') or "number" is not null),
  constraint bsb_invoices_check3 check (("company_type" is null) = ("company_id" is null))
);

alter table "better_supabase"."invoices"
  add column "archived_at" timestamptz;

alter table "better_supabase"."invoices"
  add column "deposit_amount" bigint constraint bsb_invoices_deposit_amount_check
    check ("deposit_amount" > 0);

alter table "better_supabase"."invoices"
  add column "discount_bps" integer not null default 0 constraint bsb_invoices_discount_bps_check
    check ("discount_bps" >= 0 and "discount_bps" <= 10000);

alter table "better_supabase"."invoices"
  add column "discount_amount" bigint not null default 0
    constraint bsb_invoices_discount_amount_check check ("discount_amount" >= 0);

create index invoices_tenant_status_idx
  on "better_supabase"."invoices" ("tenant_id", "status", "due_on");

create index invoices_origin_idx on "better_supabase"."invoices" ("origin_type", "origin_id");

create index invoices_original_idx on "better_supabase"."invoices" ("original_id");

create index invoices_company_idx on "better_supabase"."invoices" ("company_type", "company_id");

create index invoices_purchase_order_idx on "better_supabase"."invoices" ("purchase_order_id");

alter table "better_supabase"."invoices"
  enable row level security;

revoke all on "better_supabase"."invoices" from public, anon, authenticated;

grant select on "better_supabase"."invoices" to authenticated;

grant all on "better_supabase"."invoices" to service_role;

create policy bsb_invoices_read on "better_supabase"."invoices"
  for select
  to authenticated
  using
    (("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read')))) or
    (("tenant_id")::text, ('invoice')::text, ("id"::text)::text) in
    (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
    or (("tenant_id")::text, ("company_type")::text, ("company_id"::text)::text) in
    (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g) or
    (("tenant_id")::text, ("contact_type")::text, ("contact_id"::text)::text) in
    (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g));

create table "better_supabase"."invoice_charges" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "invoice_id"  uuid        not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "amount"      bigint      not null constraint bsb_invoice_charges_amount_check
    check ("amount" > 0),
  "currency"    char(3)     constraint bsb_invoice_charges_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "description" text        constraint bsb_invoice_charges_description_check
    check (length("description") <= 2000),
  "created_by"  uuid,
  "created_at"  timestamptz not null default now()
);

create index invoice_charges_invoice_idx on "better_supabase"."invoice_charges" ("invoice_id");

alter table "better_supabase"."invoice_charges"
  enable row level security;

revoke all on "better_supabase"."invoice_charges" from public, anon, authenticated;

grant select on "better_supabase"."invoice_charges" to authenticated;

grant all on "better_supabase"."invoice_charges" to service_role;

create policy bsb_invoice_charges_read on "better_supabase"."invoice_charges"
  for select
  to authenticated
  using (exists (select 1 from "better_supabase"."invoices" x where x."id" = "invoice_id"));

create table "better_supabase"."invoice_dunning_levels" (
  "id"             uuid        primary key default gen_random_uuid(),
  "tenant_id"      uuid        not null,
  "level"          integer     not null constraint bsb_invoice_dunning_levels_level_check
    check ("level" >= 1 and "level" <= 20),
  "days_after_due" integer     not null constraint bsb_invoice_dunning_levels_days_after_due_check
    check ("days_after_due" >= 0),
  "template_key"   text        not null constraint bsb_invoice_dunning_levels_template_key_check
    check (length("template_key") >= 1 and length("template_key") <= 200),
  "text_key"       text        constraint bsb_invoice_dunning_levels_text_key_check
    check (length("text_key") >= 1 and length("text_key") <= 200),
  "fee"            bigint      not null default 0 constraint bsb_invoice_dunning_levels_fee_check
    check ("fee" >= 0),
  "final"          boolean     not null default false,
  "created_at"     timestamptz not null default now(),
  "updated_at"     timestamptz not null default now(),
  unique ("tenant_id", "level")
);

alter table "better_supabase"."invoice_dunning_levels"
  enable row level security;

revoke all on "better_supabase"."invoice_dunning_levels" from public, anon, authenticated;

grant select on "better_supabase"."invoice_dunning_levels" to authenticated;

grant all on "better_supabase"."invoice_dunning_levels" to service_role;

create policy bsb_invoice_dunning_levels_read on "better_supabase"."invoice_dunning_levels"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."invoice_dunning_runs" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "as_of"      date        not null,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);

create index invoice_dunning_runs_tenant_idx
  on "better_supabase"."invoice_dunning_runs" ("tenant_id", "created_at" desc, "id" desc);

alter table "better_supabase"."invoice_dunning_runs"
  enable row level security;

revoke all on "better_supabase"."invoice_dunning_runs" from public, anon, authenticated;

grant select on "better_supabase"."invoice_dunning_runs" to authenticated;

grant all on "better_supabase"."invoice_dunning_runs" to service_role;

create policy bsb_invoice_dunning_runs_read on "better_supabase"."invoice_dunning_runs"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."invoice_dunning_run_items" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "run_id"       uuid        not null references "better_supabase"."invoice_dunning_runs" ("id")
    on delete cascade,
  "party_id"     text,
  "invoice_id"   uuid        not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "level"        integer     not null constraint bsb_invoice_dunning_run_items_level_check
    check ("level" >= 1),
  "text_key"     text,
  "template_key" text        not null,
  "fee"          bigint      not null default 0 constraint bsb_invoice_dunning_run_items_fee_check
    check ("fee" >= 0),
  "balance"      bigint      not null,
  "due_on"       date        not null,
  "created_at"   timestamptz not null default now(),
  unique ("run_id", "invoice_id")
);

create index invoice_dunning_run_items_run_idx
  on "better_supabase"."invoice_dunning_run_items" ("run_id", "party_id");

create index invoice_dunning_run_items_invoice_idx
  on "better_supabase"."invoice_dunning_run_items" ("invoice_id");

alter table "better_supabase"."invoice_dunning_run_items"
  enable row level security;

revoke all on "better_supabase"."invoice_dunning_run_items" from public, anon, authenticated;

grant select on "better_supabase"."invoice_dunning_run_items" to authenticated;

grant all on "better_supabase"."invoice_dunning_run_items" to service_role;

create policy bsb_invoice_dunning_run_items_read on "better_supabase"."invoice_dunning_run_items"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."invoice_dunning_history" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "invoice_id"   uuid        not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "run_id"       uuid        references "better_supabase"."invoice_dunning_runs" ("id") on delete
    set null,
  "kind"         text        not null constraint bsb_invoice_dunning_history_kind_check
    check ("kind" in ('reminder', 'handed_over')),
  "level"        integer     not null default 0,
  "text_key"     text,
  "template_key" text,
  "fee"          bigint      not null default 0,
  "balance"      bigint      not null default 0,
  "note"         text,
  "created_at"   timestamptz not null default clock_timestamp()
);

create index invoice_dunning_history_invoice_idx
  on "better_supabase"."invoice_dunning_history" ("invoice_id", "created_at");

create index invoice_dunning_history_run_idx
  on "better_supabase"."invoice_dunning_history" ("run_id")
  where "run_id" is not null;

alter table "better_supabase"."invoice_dunning_history"
  enable row level security;

revoke all on "better_supabase"."invoice_dunning_history" from public, anon, authenticated;

grant select on "better_supabase"."invoice_dunning_history" to authenticated;

grant all on "better_supabase"."invoice_dunning_history" to service_role;

create policy bsb_invoice_dunning_history_read on "better_supabase"."invoice_dunning_history"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."invoice_allocations" (
  "id"                  uuid        primary key default gen_random_uuid(),
  "tenant_id"           uuid        not null,
  "reference"           text        not null constraint bsb_invoice_allocations_reference_check
    check (length("reference") >= 1 and length("reference") <= 200),
  "party_id"            text        not null,
  "invoice_id"          uuid        not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "source"              text        not null default 'payment'
    constraint bsb_invoice_allocations_source_check
    check ("source" in ('payment', 'credit', 'import')),
  "amount"              bigint      not null constraint bsb_invoice_allocations_amount_check
    check ("amount" > 0),
  "discount"            bigint      not null default 0
    constraint bsb_invoice_allocations_discount_check check ("discount" >= 0),
  -- The ledger transactions of the cash (or credit) and of the discount.
  "payment_id" uuid,
  "discount_payment_id" uuid,
  "allocated_on"        date        not null,
  "unallocated_at"      timestamptz,
  "created_by"          uuid,
  "created_at"          timestamptz not null default now(),
  unique ("tenant_id", "reference", "invoice_id")
);

create index invoice_allocations_invoice_idx
  on "better_supabase"."invoice_allocations" ("invoice_id");

create index invoice_allocations_party_idx
  on "better_supabase"."invoice_allocations" ("tenant_id", "party_id", "created_at" desc);

alter table "better_supabase"."invoice_allocations"
  enable row level security;

revoke all on "better_supabase"."invoice_allocations" from public, anon, authenticated;

grant select on "better_supabase"."invoice_allocations" to authenticated;

grant all on "better_supabase"."invoice_allocations" to service_role;

create policy bsb_invoice_allocations_read on "better_supabase"."invoice_allocations"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

-- What each invoice line of invoice_from_sources bills: the order line,
-- shipment line or time entry and the quantity. A voided invoice releases its
-- rows, so the same source can be invoiced again.
create table "better_supabase"."invoice_line_sources" (
  "id"             uuid           primary key default gen_random_uuid(),
  "tenant_id"      uuid           not null,
  "invoice_id"     uuid           not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "position"       integer        not null,
  "source"         text           not null constraint bsb_invoice_line_sources_source_check
    check ("source" in ('order', 'shipment', 'time')),
  "source_id"      uuid           not null,
  "source_line_id" uuid,
  "order_line_id"  uuid,
  "quantity"       numeric(18, 4) not null constraint bsb_invoice_line_sources_quantity_check
    check ("quantity" > 0),
  "created_at"     timestamptz    not null default now()
);

create index invoice_line_sources_invoice_idx
  on "better_supabase"."invoice_line_sources" ("invoice_id");

create index invoice_line_sources_source_idx
  on "better_supabase"."invoice_line_sources" ("tenant_id", "source", "source_id");

create index invoice_line_sources_order_line_idx
  on "better_supabase"."invoice_line_sources" ("order_line_id")
  where "order_line_id" is not null;

create index invoice_line_sources_line_idx
  on "better_supabase"."invoice_line_sources" ("source", "source_line_id")
  where "source_line_id" is not null;

alter table "better_supabase"."invoice_line_sources"
  enable row level security;

revoke all on "better_supabase"."invoice_line_sources" from public, anon, authenticated;

grant select on "better_supabase"."invoice_line_sources" to authenticated;

grant all on "better_supabase"."invoice_line_sources" to service_role;

create policy bsb_invoice_line_sources_read on "better_supabase"."invoice_line_sources"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."e_invoice_endpoints" (
  "id"                   uuid        primary key default gen_random_uuid(),
  "tenant_id"            uuid        not null,
  "party_kind"           text        not null constraint bsb_e_invoice_endpoints_party_kind_check
    check ("party_kind" in ('organization', 'legal_entity', 'company')),
  "party_id"             text        not null constraint bsb_e_invoice_endpoints_party_id_check
    check (length("party_id") >= 1 and length("party_id") <= 150),
  -- The Electronic Address Scheme code from the Peppol EAS list, such as 0106.
  "scheme" text not null constraint bsb_e_invoice_endpoints_scheme_check
    check ("scheme" ~ '^[0-9]{4}$'),
  "endpoint_id"          text        not null constraint bsb_e_invoice_endpoints_endpoint_id_check
    check (length("endpoint_id") >= 1 and length("endpoint_id") <= 200),
  -- Where the party stands at its access point's SMP; null until it registers.
  "registration" text constraint bsb_e_invoice_endpoints_registration_check
    check
    ("registration" is null or "registration" in ('not_registered', 'sender', 'smp_registration',
    'receiver', 'rejected')),
  "registration_channel" text        constraint bsb_e_invoice_endpoints_registration_channel_check
    check
    ("registration_channel" is null or length("registration_channel") >= 1 and
    length("registration_channel") <= 100),
  "registration_reason"  text        constraint bsb_e_invoice_endpoints_registration_reason_check
    check ("registration_reason" is null or length("registration_reason") <= 2000),
  "created_at"           timestamptz not null default now(),
  "updated_at"           timestamptz not null default now()
);

create unique index e_invoice_endpoints_party_key
  on "better_supabase"."e_invoice_endpoints" ("tenant_id", "party_kind", "party_id");

create index e_invoice_endpoints_lookup_idx
  on "better_supabase"."e_invoice_endpoints" ("tenant_id", "scheme", "endpoint_id");

alter table "better_supabase"."e_invoice_endpoints"
  enable row level security;

revoke all on "better_supabase"."e_invoice_endpoints" from public, anon, authenticated;

grant select on "better_supabase"."e_invoice_endpoints" to authenticated;

grant all on "better_supabase"."e_invoice_endpoints" to service_role;

create policy bsb_e_invoice_endpoints_read on "better_supabase"."e_invoice_endpoints"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

create table "better_supabase"."e_invoice_deliveries" (
  "id"                  uuid        primary key default gen_random_uuid(),
  "tenant_id"           uuid        not null,
  "invoice_id"          uuid        references "better_supabase"."invoices" ("id") on delete
    set null,
  "direction"           text        not null constraint bsb_e_invoice_deliveries_direction_check
    check ("direction" in ('outbound', 'inbound')),
  "format"              text        constraint bsb_e_invoice_deliveries_format_check
    check ("format" is null or length("format") >= 1 and length("format") <= 100),
  "channel"             text        not null constraint bsb_e_invoice_deliveries_channel_check
    check (length("channel") >= 1 and length("channel") <= 100),
  "message_id"          text        constraint bsb_e_invoice_deliveries_message_id_check
    check ("message_id" is null or length("message_id") >= 1 and length("message_id") <= 300),
  "state"               text        not null constraint bsb_e_invoice_deliveries_state_check
    check
    ("state" in ('ready', 'queued', 'pending', 'delivered', 'approved', 'rejected', 'received',
    'unmatched')),
  "reason"              text        constraint bsb_e_invoice_deliveries_reason_check
    check ("reason" is null or length("reason") <= 2000),
  -- The last invoice response (UNCL4343): the buyer's, or ours on an inbound one.
  "response_code" text constraint bsb_e_invoice_deliveries_response_code_check
    check
    ("response_code" is null or "response_code" in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD')),
  -- The answer of ours that is being sent, or whose sending failed (a null
  -- time). A retry sends it with the same id.
  "pending_response_code" text,
  "pending_response_id" uuid,
  "pending_response_at" timestamptz,
  "document_hash"       text        constraint bsb_e_invoice_deliveries_document_hash_check
    check ("document_hash" is null or "document_hash" ~ '^[0-9a-f]{64}$'),
  -- Kept for the fiscal retention period: set once the document has a message id.
  "retention_required" boolean not null default false,
  "created_at"          timestamptz not null default now(),
  "updated_at"          timestamptz not null default now(),
  -- Only a document not yet handed to a channel has no message id.
  constraint bsb_e_invoice_deliveries_message_check check ("message_id" is
    not null or "state" = 'ready')
);

create unique index e_invoice_deliveries_message_key
  on "better_supabase"."e_invoice_deliveries" ("tenant_id", "channel", "message_id");

create index e_invoice_deliveries_invoice_idx
  on "better_supabase"."e_invoice_deliveries" ("invoice_id", "tenant_id");

create index e_invoice_deliveries_state_idx
  on "better_supabase"."e_invoice_deliveries" ("tenant_id", "direction", "state");

create index e_invoice_deliveries_channel_message_idx
  on "better_supabase"."e_invoice_deliveries" ("channel", "message_id");

alter table "better_supabase"."e_invoice_deliveries"
  enable row level security;

revoke all on "better_supabase"."e_invoice_deliveries" from public, anon, authenticated;

grant select on "better_supabase"."e_invoice_deliveries" to authenticated;

grant all on "better_supabase"."e_invoice_deliveries" to service_role;

create policy bsb_e_invoice_deliveries_read on "better_supabase"."e_invoice_deliveries"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

-- Creates a draft invoice. attrs: title (required), currency, company and
-- contact ({ type, id }), termsDays, note, origin ({ type, id }) and the
-- extra columns by name, with depositAmount and the header discount (discountBps,
-- discountAmount) when the table has them.
create or replace function "better_supabase"."create_invoice" (
  tenant uuid,
  attrs  jsonb,
  lines  jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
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
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_invoice.tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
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
  perform "better_supabase".emit_event('invoice.created', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.created:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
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
$$;

revoke execute on function "better_supabase"."create_invoice"(uuid, jsonb, jsonb) from public, anon;

grant execute
  on function "better_supabase"."create_invoice"(uuid, jsonb, jsonb)
  to authenticated, service_role;

-- Changes a draft's header. attrs: title, company and contact ({ type, id },
-- null clears), termsDays, note, depositBps, pricesIncludeTax and the extra
-- columns by name, and the header discount (discountBps, discountAmount). A key left out keeps its value.
create or replace function "better_supabase"."update_invoice" (
  invoice uuid,
  attrs   jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_company_type text := coalesce(update_invoice.attrs -> 'company' ->> 'type', 'company');
  v_company_id text := update_invoice.attrs -> 'company' ->> 'id';
  v_contact_type text := coalesce(update_invoice.attrs -> 'contact' ->> 'type', 'person');
  v_contact_id text := update_invoice.attrs -> 'contact' ->> 'id';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = update_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not edit this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = update_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft changes' using errcode = '55000', hint = 'INVOICE_NOT_DRAFT';
  end if;
  if jsonb_typeof(update_invoice.attrs) is distinct from 'object'
    or (update_invoice.attrs ? 'title' and nullif(trim(update_invoice.attrs ->> 'title'), '') is null) then
    raise exception 'attrs is an object, and a title isn''t empty' using errcode = '22023', hint = 'INVOICE_ATTRS_INVALID';
  end if;
  -- expectedVersion is the updatedAt the caller read, compared on the locked row (ADR 0809).
  if update_invoice.attrs ? 'expectedVersion' and v_row."updated_at" is distinct from (update_invoice.attrs ->> 'expectedVersion')::timestamptz then
    raise exception 'the invoice changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_invoice.attrs ->> 'purchaseOrderId' is not null then
    if v_row."direction" is distinct from 'purchase' then
      raise exception 'only a purchase bill refers to a purchase order' using errcode = '22023', hint = 'INVOICE_PURCHASE_ORDER_INVALID';
    end if;
    if not exists (select 1 from "better_supabase"."purchase_orders" y where y."id"::text = (update_invoice.attrs ->> 'purchaseOrderId') and y."tenant_id" = v_row."tenant_id") then
      raise exception 'no such purchase order in this organization' using errcode = 'P0002', hint = 'INVOICE_PURCHASE_ORDER_NOT_FOUND';
    end if;
  end if;
  if update_invoice.attrs ? 'dimensions' and jsonb_typeof(update_invoice.attrs -> 'dimensions') not in ('object', 'null') then
    raise exception 'dimensions is an object of dimension keys and value codes' using errcode = '22023', hint = 'INVOICE_ATTRS_INVALID';
  end if;
  if v_company_id is not null and not (case v_company_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_company_id)::uuid and s."id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_company_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_company_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_company_type, v_company_id, 'read')) then
    raise exception 'the company is unknown or not readable in this organization' using errcode = '42501', hint = 'INVOICE_COMPANY_FORBIDDEN';
  end if;
  if v_contact_id is not null and not (case v_contact_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_contact_id)::uuid and s."id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_contact_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_contact_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_row."tenant_id"::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(v_contact_type, v_contact_id, 'read')) then
    raise exception 'the contact is unknown or not readable in this organization' using errcode = '42501', hint = 'INVOICE_CONTACT_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."invoices" x set
      "title" = case when update_invoice.attrs ? 'title' then trim(update_invoice.attrs ->> 'title') else x."title" end,
      "company_type" = case when update_invoice.attrs ? 'company' then case when v_company_id is null then null else v_company_type end else x."company_type" end,
      "company_id" = case when update_invoice.attrs ? 'company' then v_company_id else x."company_id" end,
      "contact_type" = case when update_invoice.attrs ? 'contact' then case when v_contact_id is null then null else v_contact_type end else x."contact_type" end,
      "contact_id" = case when update_invoice.attrs ? 'contact' then v_contact_id else x."contact_id" end,
      "terms_days" = case when update_invoice.attrs ? 'termsDays' then (update_invoice.attrs ->> 'termsDays')::integer else x."terms_days" end,
      "note" = case when update_invoice.attrs ? 'note' then update_invoice.attrs ->> 'note' else x."note" end,
      "deposit_bps" = case when update_invoice.attrs ? 'depositBps' then (update_invoice.attrs ->> 'depositBps')::integer else x."deposit_bps" end,
      "prices_include_tax" = case when update_invoice.attrs ? 'pricesIncludeTax' then coalesce((update_invoice.attrs ->> 'pricesIncludeTax')::boolean, false) else x."prices_include_tax" end,
      "deposit_amount" = case when update_invoice.attrs ? 'depositAmount' then (update_invoice.attrs ->> 'depositAmount')::bigint else x."deposit_amount" end,
      "discount_bps" = case when update_invoice.attrs ? 'discountBps' then coalesce((update_invoice.attrs ->> 'discountBps')::integer, 0) else x."discount_bps" end,
      "discount_amount" = case when update_invoice.attrs ? 'discountAmount' then coalesce((update_invoice.attrs ->> 'discountAmount')::bigint, 0) else x."discount_amount" end,
      "supplier_reference" = case when update_invoice.attrs ? 'supplierReference' then nullif(trim(update_invoice.attrs ->> 'supplierReference'), '') else x."supplier_reference" end,
      "purchase_order_id" = case when update_invoice.attrs ? 'purchaseOrderId' then (update_invoice.attrs ->> 'purchaseOrderId')::uuid else x."purchase_order_id" end,
      "dimensions" = case when update_invoice.attrs ? 'dimensions' then coalesce(nullif(update_invoice.attrs -> 'dimensions', 'null'::jsonb), '{}'::jsonb) else x."dimensions" end,
      "buyer_reference" = case when update_invoice.attrs ? 'buyerReference' then nullif(trim(update_invoice.attrs ->> 'buyerReference'), '') else x."buyer_reference" end,
      "order_reference" = case when update_invoice.attrs ? 'orderReference' then nullif(trim(update_invoice.attrs ->> 'orderReference'), '') else x."order_reference" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation or invalid_text_representation or not_null_violation or numeric_value_out_of_range then
    raise exception 'an invoice field has an invalid value' using errcode = '22023', hint = 'INVOICE_ATTRS_INVALID';
  end;
  if update_invoice.attrs ? 'pricesIncludeTax' or update_invoice.attrs ? 'discountBps' or update_invoice.attrs ? 'discountAmount' then
    perform "better_supabase"."set_invoice_lines_recount"(v_row."id");
  end if;
  perform "better_supabase".emit_event('invoice.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.updated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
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
$$;

revoke execute on function "better_supabase"."update_invoice"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."update_invoice"(uuid, jsonb)
  to authenticated, service_role;

-- Deletes a draft with its lines and charges. An issued invoice is voided instead.
create or replace function "better_supabase"."delete_invoice" (
  invoice uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
  perform "better_supabase".emit_event('invoice.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.deleted:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  return true;
end;
$$;

revoke execute on function "better_supabase"."delete_invoice"(uuid) from public, anon;

grant execute on function "better_supabase"."delete_invoice"(uuid) to authenticated, service_role;

-- Archives an invoice of any status. It needs the archivedAt column in
-- blocks.invoices.columns.invoices; an archived invoice keeps its number,
-- lines and payments.
create or replace function "better_supabase"."archive_invoice" (
  invoice uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = archive_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not archive this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = archive_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."archived_at" is not null then
    return true;
  end if;
  update "better_supabase"."invoices" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_row."id";
  perform "better_supabase".emit_event('invoice.archived', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.archived:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  return true;
end;
$$;

revoke execute on function "better_supabase"."archive_invoice"(uuid) from public, anon;

grant execute on function "better_supabase"."archive_invoice"(uuid) to authenticated, service_role;

-- Restores an archived invoice. It needs the archivedAt column in
-- blocks.invoices.columns.invoices; an archived invoice keeps its number,
-- lines and payments.
create or replace function "better_supabase"."restore_invoice" (
  invoice uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = restore_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not restore this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = restore_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."archived_at" is null then
    return true;
  end if;
  update "better_supabase"."invoices" x set "archived_at" = null, "updated_at" = now() where x."id" = v_row."id";
  perform "better_supabase".emit_event('invoice.restored', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.restored:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  return true;
end;
$$;

revoke execute on function "better_supabase"."restore_invoice"(uuid) from public, anon;

grant execute on function "better_supabase"."restore_invoice"(uuid) to authenticated, service_role;

create table "better_supabase"."invoice_lines" (
  "id"                 uuid           primary key default gen_random_uuid(),
  "tenant_id"          uuid           not null,
  "parent_id"          uuid           not null references "better_supabase"."invoices" ("id")
    on delete cascade,
  "product_type"       text,
  "product_id"         text,
  "description"        text           not null constraint bsb_invoice_lines_description_check
    check (length("description") >= 1 and length("description") <= 2000),
  "quantity"           numeric(18, 4) not null constraint bsb_invoice_lines_quantity_check
    check ("quantity" > 0),
  "unit_amount"        bigint         not null,
  "discount_bps"       integer        not null default 0
    constraint bsb_invoice_lines_discount_bps_check
    check ("discount_bps" >= 0 and "discount_bps" <= 10000),
  "tax_rate_bps"       integer        not null default 0
    constraint bsb_invoice_lines_tax_rate_bps_check
    check ("tax_rate_bps" >= 0 and "tax_rate_bps" <= 100000),
  "tax_code"           text,
  "tax_code_id"        uuid,
  "unit_cost"          bigint,
  "discount_amount"    bigint         not null default 0
    constraint bsb_invoice_lines_discount_amount_check check ("discount_amount" >= 0),
  "cost_source"        text           constraint bsb_invoice_lines_cost_source_check
    check ("cost_source" in ('catalog', 'average', 'manual', 'imported')),
  "location_id"        uuid,
  "bin_id"             uuid,
  "billing_party"      text           not null default 'customer'
    constraint bsb_invoice_lines_billing_party_check
    check
    ("billing_party" in ('customer', 'internal', 'own_warranty', 'supplier_warranty',
    'cost_account')),
  "billing_party_id"   text,
  "billing_account_id" uuid,
  "dimensions"         jsonb          not null default '{}'::jsonb
    constraint bsb_invoice_lines_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  "position"           integer        not null,
  "created_at"         timestamptz    not null default now(),
  constraint bsb_invoice_lines_check check (("product_type" is null) = ("product_id" is null))
);

alter table "better_supabase"."invoice_lines"
  add column "unit" text constraint "bsb_invoice_lines_unit"
    check (length("unit") >= 1 and length("unit") <= 40);

create index "invoice_lines_parent_idx"
  on "better_supabase"."invoice_lines" ("parent_id", "position");

alter table "better_supabase"."invoice_lines"
  enable row level security;

revoke all on "better_supabase"."invoice_lines" from public, anon, authenticated;

grant select on "better_supabase"."invoice_lines" to authenticated;

grant all on "better_supabase"."invoice_lines" to service_role;

create policy bsb_invoice_lines_read on "better_supabase"."invoice_lines"
  for select
  to authenticated
  using (exists (select 1 from "better_supabase"."invoices" x where x."id" = "parent_id"));

-- The totals a record's counted lines give, as jsonb: tenant, list, discount,
-- subtotal, tax, total and the groups per rate and code (rate, code, net, tax,
-- gross, discount). Writes nothing. Only the block's definer functions call
-- it, so it runs with their rights.
create or replace function "better_supabase"."invoice_totals_by_rate" (
  parent uuid
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_tenant uuid;
  v_inclusive boolean;
  v_record_bps integer;
  v_record_amount bigint;
  v_restriction integer;
  v_list bigint;
  v_line_discount bigint;
  v_net bigint;
  v_record_discount bigint;
  v_groups jsonb;
  v_discount bigint;
  v_subtotal bigint;
  v_tax bigint;
  v_total bigint;
  v_document record;
begin
  select x."tenant_id", x."prices_include_tax", x."discount_bps", x."discount_amount", coalesce((select z."credit_restriction_bps" from "better_supabase"."payment_terms" z where z."id" = x."payment_terms_id"), 0)
    into v_tenant, v_inclusive, v_record_bps, v_record_amount, v_restriction
  from "better_supabase"."invoices" x where x."id" = invoice_totals_by_rate.parent;
  select coalesce(sum(round(l."quantity" * l."unit_amount")), 0), coalesce(sum((round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))), 0)
    into v_list, v_line_discount
  from "better_supabase"."invoice_lines" l where l."parent_id" = invoice_totals_by_rate.parent and true;
  v_net := v_list - v_line_discount;
  v_record_discount := case
    when v_net > 0 then least(v_net, round(v_net * coalesce(v_record_bps, 0) / 10000.0)::bigint + coalesce(v_record_amount, 0))
    else 0
  end;
  for v_document in select x."kind" as kind, coalesce(x."discount_bps", 0) as bps, coalesce(x."amount", 0) as amount
    from "better_supabase"."document_discounts" x
    where x."subject_id" = invoice_totals_by_rate.parent and x."subject_type" = 'invoice'
    order by x."sequence", x."created_at", x."id" loop
    exit when v_record_discount >= v_net;
    v_record_discount := v_record_discount + least(v_net - v_record_discount, case v_document.kind
      when 'percentage' then round((v_net - v_record_discount) * v_document.bps / 10000.0)::bigint
      else v_document.amount
    end);
  end loop;
  with grouped as (
    select l."tax_rate_bps" as rate, l."tax_code" as code, sum(round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))) as amount,
      0 as fixed
    from "better_supabase"."invoice_lines" l where l."parent_id" = invoice_totals_by_rate.parent and true
    group by 1, 2
  ), shared as (
    select g.rate, g.code, g.amount, g.fixed, g.amount as base,
      case when v_net > 0
        then round(v_record_discount * sum(g.amount) over w / v_net) - round(v_record_discount * (sum(g.amount) over w - g.amount) / v_net)
        else 0
      end as share
    from grouped g
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ), taxed as (
    select s.rate, s.code, s.share, s.amount - s.share as amount,
      s.fixed + round((s.base - s.share) * (10000 - v_restriction) * s.rate / (10000.0 * (case when v_inclusive then 10000.0 + s.rate else 10000.0 end))) as tax
    from shared s
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'rate', x.rate,
      'code', x.code,
      'net', case when v_inclusive then x.amount - x.tax else x.amount end,
      'tax', x.tax,
      'discount', x.share,
      'gross', case when v_inclusive then x.amount else x.amount + x.tax end
    ) order by x.rate, x.code nulls first), '[]'::jsonb)
    into v_groups
  from taxed x;
  select coalesce(sum(r.net), 0), coalesce(sum(r.tax), 0), coalesce(sum(r.gross), 0)
    into v_subtotal, v_tax, v_total
  from jsonb_to_recordset(v_groups) r(net bigint, tax bigint, gross bigint);
  v_discount := v_line_discount + v_record_discount;
  return jsonb_build_object('tenant', v_tenant, 'list', v_list, 'discount', v_discount, 'subtotal', v_subtotal, 'tax', v_tax, 'total', v_total, 'groups', v_groups);
end;
$$;

revoke execute
  on function "better_supabase"."invoice_totals_by_rate"(uuid)
  from public, anon, authenticated;

-- Writes a record's totals from its counted lines: an optional line counts
-- only when the customer took it. The record discount is spread over the tax
-- rates in proportion to their amounts, and tax is counted once per rate, so
-- the totals and the tax per rate always add up.
create or replace function "better_supabase"."set_invoice_lines_recount" (
  parent uuid
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
  v_inclusive boolean;
  v_record_bps integer;
  v_record_amount bigint;
  v_restriction integer;
  v_list bigint;
  v_line_discount bigint;
  v_net bigint;
  v_record_discount bigint;
  v_groups jsonb;
  v_discount bigint;
  v_subtotal bigint;
  v_tax bigint;
  v_total bigint;
  v_document record;
  v_values jsonb;
begin
  v_values := "better_supabase"."invoice_totals_by_rate"(set_invoice_lines_recount.parent);
  if v_values is null then
    return;
  end if;
  v_tenant := (v_values ->> 'tenant')::uuid;
  v_list := (v_values ->> 'list')::bigint;
  v_discount := (v_values ->> 'discount')::bigint;
  v_subtotal := (v_values ->> 'subtotal')::bigint;
  v_tax := (v_values ->> 'tax')::bigint;
  v_total := (v_values ->> 'total')::bigint;
  v_groups := v_values -> 'groups';

  update "better_supabase"."invoices" x set
    "list_total" = v_list,
    "discount_total" = v_discount,
    "subtotal" = v_subtotal,
    "tax_total" = v_tax,
    "total" = v_total
  where x."id" = set_invoice_lines_recount.parent;
end;
$$;

revoke execute
  on function "better_supabase"."set_invoice_lines_recount"(uuid)
  from public, anon, authenticated;

-- Recounts each record a statement touched once, in id order so concurrent
-- statements lock the records in the same order. A transition table needs a
-- trigger per event, so there are three triggers on one function. The
-- transition tables are read through execute because plpgsql_check (db lint)
-- doesn't know them.
create or replace function better_supabase.bsb_invoice_lines_totals()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_parent uuid;
begin
  for v_parent in execute case tg_op
    when 'INSERT' then 'select distinct n."parent_id" from new_rows n order by 1'
    when 'DELETE' then 'select distinct o."parent_id" from old_rows o order by 1'
    else 'select parent from (
      select n."parent_id" as parent from new_rows n
      join old_rows o on o."id" = n."id"
      where n."quantity" is distinct from o."quantity"
        or n."unit_amount" is distinct from o."unit_amount"
      union
      select n."parent_id" from new_rows n
      where not exists (select 1 from old_rows o where o."id" = n."id")
      union
      select o."parent_id" from old_rows o
      where not exists (select 1 from new_rows n where n."id" = o."id")
    ) changed order by 1'
  end loop
    perform "better_supabase"."set_invoice_lines_recount"(v_parent);
  end loop;
  return null;
end;
$$;

revoke execute
  on function better_supabase.bsb_invoice_lines_totals()
  from public, anon, authenticated;

create trigger bsb_invoice_lines_totals_insert
  after insert on "better_supabase"."invoice_lines"
referencing new table as new_rows
  for each statement
  execute function better_supabase.bsb_invoice_lines_totals();

create trigger bsb_invoice_lines_totals_update
  after update on "better_supabase"."invoice_lines"
referencing old table as old_rows new table as new_rows
  for each statement
  execute function better_supabase.bsb_invoice_lines_totals();

create trigger bsb_invoice_lines_totals_delete
  after delete on "better_supabase"."invoice_lines"
referencing old table as old_rows
  for each statement
  execute function better_supabase.bsb_invoice_lines_totals();

-- Replaces a record's lines with lines: a list of { description, quantity,
-- unitAmount (minor units as text), currency, discountBps, taxRateBps,
-- taxCode, product: { type, id } }. A line's currency must be the record's.
-- Returns the record's totals as text, with its currency.
create or replace function "better_supabase"."set_invoice_lines" (
  parent uuid,
  lines  jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_parent uuid := set_invoice_lines.parent;
  v_tenant uuid;
  v_currency text;
  v_open boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id", x."currency", coalesce(not (x."status" <> 'draft'), false) into v_tenant, v_currency, v_open from "better_supabase"."invoices" x where x."id" = v_parent;
  if v_tenant is null then
    raise exception 'no such record, or its lines are locked' using errcode = 'P0002', hint = 'LINES_RECORD_INVALID';
  end if;
  if not exists (select 1 from "better_supabase"."invoices" x where x."id" = v_parent and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', x."id"))) then
    raise exception 'no such record, or its lines are locked' using errcode = 'P0002', hint = 'LINES_RECORD_INVALID';
  end if;
  if not v_open then
    raise exception 'no such record, or its lines are locked' using errcode = 'P0002', hint = 'LINES_RECORD_INVALID';
  end if;
  if not exists (select 1 from "better_supabase"."invoices" x where x."id" = v_parent and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) then
    if exists (select 1 from "better_supabase"."invoices" x where x."id" = v_parent and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', x."id"))) then
      raise exception 'you may not edit this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(set_invoice_lines.lines, '[]')) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'LINES_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(set_invoice_lines.lines) x where x.value ? 'currency' and x.value ->> 'currency' is distinct from v_currency) then
    raise exception 'every line must be in the record''s currency' using errcode = '22023', hint = 'LINES_CURRENCY';
  end if;
  delete from "better_supabase"."invoice_lines" l where l."parent_id" = v_parent;
  begin
    insert into "better_supabase"."invoice_lines" ("tenant_id", "parent_id", "product_type", "product_id", "description", "quantity", "unit_amount", "discount_bps", "tax_rate_bps", "tax_code", "tax_code_id", "unit_cost", "discount_amount", "cost_source", "location_id", "bin_id", "billing_party", "billing_party_id", "billing_account_id", "dimensions", "unit", "position")
    select v_tenant,
      v_parent,
      x.value -> 'product' ->> 'type',
      x.value -> 'product' ->> 'id',
      x.value ->> 'description',
      coalesce((x.value ->> 'quantity')::numeric, 1),
      (x.value ->> 'unitAmount')::bigint,
      coalesce((x.value ->> 'discountBps')::integer, 0),
      coalesce((x.value ->> 'taxRateBps')::integer, 0),
      x.value ->> 'taxCode',
      nullif(x.value ->> 'taxCodeId', '')::uuid,
      (x.value ->> 'unitCost')::bigint,
      coalesce((x.value ->> 'discountAmount')::bigint, 0),
      nullif(x.value ->> 'costSource', ''),
      nullif(x.value ->> 'locationId', '')::uuid,
      nullif(x.value ->> 'binId', '')::uuid,
      coalesce(nullif(x.value ->> 'billingParty', ''), 'customer'),
      nullif(x.value ->> 'billingPartyId', ''),
      nullif(x.value ->> 'billingAccountId', '')::uuid,
      coalesce(nullif(x.value -> 'dimensions', 'null'::jsonb), '{}'::jsonb),
      case when x.value ? 'unit' then nullif(trim(x.value ->> 'unit'), '') else better_supabase.column_default('"better_supabase"."invoice_lines"', 'unit', (null::"better_supabase"."invoice_lines")."unit") end,
      x.ordinality::integer
    from jsonb_array_elements(coalesce(set_invoice_lines.lines, '[]')) with ordinality x;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'every line needs a description, a positive quantity and a unit amount' using errcode = '22023', hint = 'LINES_INVALID';
  end;
  perform "better_supabase"."set_invoice_lines_recount"(v_parent);
  return (select jsonb_build_object(
    'listTotal', x."list_total"::text, 'discountTotal', x."discount_total"::text,
    'subtotal', x."subtotal"::text, 'taxTotal', x."tax_total"::text, 'total', x."total"::text,
    'currency', x."currency")
    from "better_supabase"."invoices" x where x."id" = v_parent);
end;
$$;

revoke execute on function "better_supabase"."set_invoice_lines"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."set_invoice_lines"(uuid, jsonb)
  to authenticated, service_role;

-- Issues a draft: it gets the next number of its kind (gapless, so a
-- number is only taken when the invoice is final), its issue and due date,
-- and its lines freeze. A credit note reduces the balance of its original.
-- actor: who issued it, for the state machine's history.

-- fixed_number: a historical number to keep as is, only while an import runs
-- (better_supabase.import_run()); NUMBER_FIXED_FORBIDDEN otherwise. The counter
-- of its series (kind, direction, legal entity, period) rises to it.
create or replace function "better_supabase"."issue_invoice" (
  invoice      uuid,
  issued_on    date,
  due_on       date  default null,
  actor        jsonb default null,
  fixed_number text  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_original "better_supabase"."invoices";
  v_seq bigint;
  v_identifier text;
  v_issued_on date := coalesce(issue_invoice.issued_on, current_date);
  v_was text;
  v_warnings jsonb;
  v_early_bps integer;
  v_early_days integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = issue_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not issue this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = issue_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  
  if v_row."status" <> 'draft' then
    raise exception 'the invoice was already issued' using errcode = 'PT409', hint = 'INVOICE_NOT_DRAFT';
  end if;
  if not exists (select 1 from "better_supabase"."invoice_lines" x where x."parent_id" = v_row."id") then
    raise exception 'an invoice needs a line before it is issued' using errcode = '23514', hint = 'INVOICE_EMPTY';
  end if;
  if issue_invoice.due_on < v_issued_on then
    raise exception 'an invoice falls due on or after its issue date' using errcode = '22023', hint = 'INVOICE_DUE_INVALID';
  end if;
  if issue_invoice.actor is not null then
    if jsonb_typeof(issue_invoice.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(issue_invoice.actor ->> 'ip', '')::inet, nullif(issue_invoice.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(issue_invoice.actor::text, '') else coalesce(nullif(issue_invoice.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_invoice_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  perform "better_supabase"."issue_invoice_tax"(v_row."id", v_issued_on);
  select z."discount_bps", z."discount_days" into v_early_bps, v_early_days
  from "better_supabase"."payment_terms" z where z."id" = v_row."payment_terms_id";
  if v_row."kind" = 'credit_note' then
    select * into v_original from "better_supabase"."invoices" x where x."id" = v_row."original_id" for update;
    if v_row."total" > v_original."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_original."id"), 0) - v_original."credited_total" then
      raise exception 'a credit note can''t exceed the invoice''s total less its earlier credits' using errcode = '23514', hint = 'INVOICE_CREDIT_TOO_LARGE';
    end if;
    if v_row."direction" = 'purchase' then
      if coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'purchase_credit_note' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end)) is not null then
    v_identifier := coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'purchase_credit_note' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end));
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_identifier from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and x."number" = v_seq and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id)) then
      perform set_config('better_supabase.number_reassigned', v_identifier, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':purchase_credit_note' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
      select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
      v_identifier := 'BCN-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':purchase_credit_note' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
  select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
  v_identifier := 'BCN-' || v_seq::text;
  end if;
    else
      if coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'credit_note' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end)) is not null then
    v_identifier := coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'credit_note' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end));
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_identifier from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and x."number" = v_seq and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id)) then
      perform set_config('better_supabase.number_reassigned', v_identifier, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':credit_note' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
      select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
      v_identifier := 'CN-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':credit_note' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
  select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'credit_note') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
  v_identifier := 'CN-' || v_seq::text;
  end if;
    end if;
  else
    if v_row."direction" = 'purchase' then
      if coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'purchase_bill' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end)) is not null then
    v_identifier := coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'purchase_bill' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end));
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_identifier from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and x."number" = v_seq and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id)) then
      perform set_config('better_supabase.number_reassigned', v_identifier, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':purchase_bill' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
      select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
      v_identifier := 'BILL-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':purchase_bill' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
  select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'purchase' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
  v_identifier := 'BILL-' || v_seq::text;
  end if;
    else
      if coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'invoice' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end)) is not null then
    v_identifier := coalesce(issue_invoice.fixed_number, (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'invoice' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end));
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_identifier from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and x."number" = v_seq and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id)) then
      perform set_config('better_supabase.number_reassigned', v_identifier, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':invoice' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
      select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
      v_identifier := 'INV-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row."tenant_id"::text || ':invoice' || ':' || "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id), 0));
  select coalesce(max(x."number"), 0) + 1 into v_seq from (select * from "better_supabase"."invoices" k where k."direction" = 'sales' and k."kind" = 'invoice') x where x."tenant_id" = v_row."tenant_id" and "better_supabase"."number_scope"(x."tenant_id", x.legal_entity_id) = "better_supabase"."number_scope"(v_row."tenant_id", v_row.legal_entity_id);
  v_identifier := 'INV-' || v_seq::text;
  end if;
    end if;
  end if;
  if v_row."kind" = 'invoice' and not v_row."direction" = 'purchase' and coalesce(v_row."company_id"::text, v_row."contact_id"::text) is not null then
    declare
      v_limit bigint;
      v_block text;
    begin
      select s.credit_limit, s.credit_block into v_limit, v_block from (select p."credit_limit", p."credit_currency", p."credit_block" from "better_supabase"."companies" p where p."id" = better_supabase.try_column_type(coalesce(v_row."company_id"::text, v_row."contact_id"::text), (null::"better_supabase"."companies")."id") and p."tenant_id" = v_row."tenant_id" and p."merged_into" is null union all select p."credit_limit", p."credit_currency", p."credit_block" from "better_supabase"."people" p where p."id" = better_supabase.try_column_type(coalesce(v_row."company_id"::text, v_row."contact_id"::text), (null::"better_supabase"."people")."id") and p."tenant_id" = v_row."tenant_id" and p."merged_into" is null) s(credit_limit, credit_currency, credit_block)
      where s.credit_limit is not null and coalesce(s.credit_currency, v_row."currency") = v_row."currency"
      order by s.credit_limit limit 1;
      if v_limit is not null and v_block is distinct from 'none' and (select coalesce(sum((o."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = o."id"), 0) - o."credited_total" - o."paid_total")), 0) from "better_supabase"."invoices" o
        where o."tenant_id" = v_row."tenant_id" and o."id" <> v_row."id" and o."currency" = v_row."currency"
          and coalesce(o."company_id"::text, o."contact_id"::text) = coalesce(v_row."company_id"::text, v_row."contact_id"::text) and not o."direction" = 'purchase'
          and o."kind" = 'invoice' and o."status" in ('issued', 'partially_paid')) + v_row."total" > v_limit and not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'orders.override_credit'), false)) then
        if v_block = 'soft' then
          v_warnings := coalesce(v_warnings, '[]'::jsonb) || jsonb_build_array(jsonb_build_object(
            'code', 'INVOICE_CREDIT_LIMIT_EXCEEDED', 'message', 'this invoice takes the customer over their credit limit', 'limit', v_limit::text));
        else
          raise exception 'this invoice takes the customer over their credit limit' using errcode = '55000', hint = 'INVOICE_CREDIT_LIMIT_EXCEEDED';
        end if;
      end if;
    end;
  end if;
  update "better_supabase"."invoices" x set "status" = 'issued', "number" = v_seq, "identifier" = v_identifier,
    "issued_on" = v_issued_on,
    "due_on" = coalesce(issue_invoice.due_on, v_issued_on + x."terms_days"),
    "discount_due_on" = case when coalesce(v_early_bps, 0) > 0 and x."kind" = 'invoice' then v_issued_on + v_early_days end,
    "discount_amount_early" = case when coalesce(v_early_bps, 0) > 0 and x."kind" = 'invoice'
      then ((x."total"::numeric * v_early_bps + 5000) / 10000)::bigint end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('invoice.issued', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text, 'currency', v_row."currency", 'dueOn', v_row."due_on"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.issued:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  -- An invoice with nothing to pay, such as a final invoice its deposits
  -- cover, is paid the moment it is issued: no payment can settle it later.
  if v_row."kind" <> 'credit_note' and (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total") <= 0 then
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
    if v_row."status" = 'paid' then
      perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.paid:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
    end if;
  end if;
  if v_row."kind" = 'credit_note' then
    v_was := v_original."status"::text;
    update "better_supabase"."invoices" x set "credited_total" = x."credited_total" + v_row."total", "updated_at" = now()
    where x."id" = v_original."id"
    returning * into v_original;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + 0),
    "updated_at" = now()
  where x."id" = v_original."id"
  returning * into v_original;
  if v_original."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_original."id"
    returning * into v_original;
  end if;
    perform "better_supabase".emit_event('invoice.credited', jsonb_build_object('organizationId', v_original."tenant_id", 'invoiceId', v_original."id", 'subjectType', 'invoice', 'subjectId', v_original."id"::text, 'identifier', v_original."identifier", 'creditNoteId', v_row."id", 'amount', v_row."total"::text), 'invoices/' || v_original."id"::text, (v_original."tenant_id"::text)::text, 'invoice.credited:' || v_original."id"::text || ':' || coalesce(v_original."updated_at"::text, ''), 'better-supabase/invoices');
    if v_original."status" = 'paid' and v_was <> 'paid' then
      perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_original."tenant_id", 'invoiceId', v_original."id", 'subjectType', 'invoice', 'subjectId', v_original."id"::text, 'identifier', v_original."identifier", 'total', v_original."total"::text), 'invoices/' || v_original."id"::text, (v_original."tenant_id"::text)::text, 'invoice.paid:' || v_original."id"::text || ':' || coalesce(v_original."updated_at"::text, ''), 'better-supabase/invoices');
    end if;
  end if;
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice', v_row."id"::text);
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invoice_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb))|| case when v_warnings is null then '{}'::jsonb else jsonb_build_object('warnings', v_warnings) end;
end;
$$;

revoke execute
  on function "better_supabase"."issue_invoice"(uuid, date, date, jsonb, text)
  from public, anon;

grant execute
  on function "better_supabase"."issue_invoice"(uuid, date, date, jsonb, text)
  to authenticated, service_role;

-- Records a payment (a negative amount is a refund) in the invoice's
-- currency as a ledger transaction from the invoice's receivable account to
-- cash. A reference, such as a bank or payment provider id, is unique per
-- organization, so recording the same payment twice adds it once. actor:
-- who recorded it, and reason: why the status changes, for the state
-- machine's history.

create or replace function "better_supabase"."record_invoice_payment" (
  invoice   uuid,
  amount    bigint,
  currency  text,
  paid_at   timestamptz,
  method    text,
  reference text,
  note      text        default null,
  actor     jsonb       default null,
  reason    text        default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_payment uuid;
  v_reference text;
  v_was text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = record_invoice_payment.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not record a payment on this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = record_invoice_payment.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."kind" <> 'invoice' or v_row."status" not in ('issued', 'partially_paid', 'paid') then
    raise exception 'only an issued invoice takes payments' using errcode = '55000', hint = 'INVOICE_NOT_PAYABLE';
  end if;
  if coalesce(record_invoice_payment.amount, 0) = 0 then
    raise exception 'a payment has an amount' using errcode = '22023', hint = 'INVOICE_PAYMENT_INVALID';
  end if;
  if upper(record_invoice_payment.currency) is distinct from v_row."currency" then
    raise exception 'a payment must be in the invoice''s currency' using errcode = '22023', hint = 'INVOICE_CURRENCY_MISMATCH';
  end if;
  if v_row."direction" = 'purchase' and v_row."purchase_order_id" is not null and record_invoice_payment.amount > 0
    and "better_supabase"."invoice_match_result"(v_row."id") ->> 'status' <> 'matched'
    and not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.override_match'), false)) then
    raise exception 'the bill doesn''t match its purchase order and receipts; someone with invoices.override_match can pay it' using errcode = '55000', hint = 'INVOICE_MATCH_FAILED';
  end if;
  if record_invoice_payment.actor is not null then
    if jsonb_typeof(record_invoice_payment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(record_invoice_payment.actor ->> 'ip', '')::inet, nullif(record_invoice_payment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(record_invoice_payment.actor::text, '') else coalesce(nullif(record_invoice_payment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  -- A recorded reference is a replay that adds nothing, so it skips the check.
  v_reference := nullif(trim(record_invoice_payment.reference), '');
  if v_reference is not null and exists (
    select 1 from "better_supabase"."ledger_transactions" y
    where y."tenant_id" = v_row."tenant_id" and y."idempotency_key" = 'invoice-payment:' || v_reference
  ) then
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
  if record_invoice_payment.amount < 0 and v_row."paid_total" + record_invoice_payment.amount < 0 then
    raise exception 'a refund can''t exceed what was paid' using errcode = '23514', hint = 'INVOICE_REFUND_TOO_LARGE';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_invoice_payment"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_row."id", record_invoice_payment.amount;
    end if;
  end;
  v_was := v_row."status";
  perform set_config('better_supabase.transition_reason', coalesce(nullif(trim(record_invoice_payment.reason), ''), ''), true);
  v_payment := "better_supabase"."ledger_post"(v_row."tenant_id", case when record_invoice_payment.amount < 0 then 'invoice.refund' else 'invoice.payment' end,
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'receivable',
      'invoice:' || v_row."id"::text, 'Receivable ' || coalesce(v_row."identifier", v_row."id"::text),
      v_row."currency"::text, 0::smallint, 'invoices', v_row."id"::text,
      null, true, 'invoices.read', 'invoices', null), 'amount', -record_invoice_payment.amount),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'cash',
      case when v_row."direction" = 'purchase' then 'invoices:paid:' || v_row."currency" else 'invoices:cash:' || v_row."currency" end, 'Invoice payments ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null,
      null, true, 'invoices.read', 'invoices', null), 'amount', record_invoice_payment.amount)),
    'invoices', v_row."id"::text, null,
    case when v_reference is not null then 'invoice-payment:' || v_reference end, coalesce(record_invoice_payment.paid_at, now()),
    jsonb_strip_nulls(jsonb_build_object('invoiceId', v_row."id", 'method', record_invoice_payment.method, 'reference', v_reference, 'note', nullif(trim(record_invoice_payment.note), ''))));
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + record_invoice_payment.amount),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_payment', v_payment::text);
  end if;
  perform set_config('better_supabase.transition_reason', '', true);
  perform "better_supabase".emit_event('invoice.payment_recorded', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', v_payment, 'amount', record_invoice_payment.amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.payment_recorded:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  if v_row."status" = 'paid' and v_was <> 'paid' then
    perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.paid:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invoice_payment"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_payment;
    end if;
  end;
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function
    "better_supabase"."record_invoice_payment"(uuid, bigint, text, timestamptz, text, text, text,
    jsonb, text)
  from public, anon;

grant execute
  on function
    "better_supabase"."record_invoice_payment"(uuid, bigint, text, timestamptz, text, text, text,
    jsonb, text)
  to authenticated, service_role;

create or replace function "better_supabase"."list_invoice_payments" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
begin
  select * into v_row from "better_supabase"."invoices" x where x."id" = list_invoice_payments.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false));
  if v_row."id" is null then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return jsonb_build_object('currency', v_row."currency", 'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."list_invoice_payments"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_invoice_payments"(uuid)
  to authenticated, service_role;

-- One keyset page of a tenant's invoices, newest first: { items, next, more,
-- total?, facets?, count? }. Filters: status, currency, kind (lists), subjectType
-- with subjectId (the record's invoices), q (number), archived (archived
-- invoices stay out unless it is set: ["true"] lists only them, ["true",
-- "false"] lists both). Rows the caller can't read stay out.
create or replace function "better_supabase"."page_invoices" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_invoices.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', page_invoices.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'currency') then
      raise exception 'facet is one of status, currency' using errcode = '22023', hint = 'INVOICE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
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
      select 1 from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'dueOn', 'total') then
    raise exception 'sort is one of createdAt, dueOn, total' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') >= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') > (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" < (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") < ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."total")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."total" >= (v_after ->> 0)::bigint and ((x."total" > (v_after ->> 0)::bigint) or (x."total" = (v_after ->> 0)::bigint and x."id" < (v_after ->> 1)::uuid))))
      order by x."total" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as j, jsonb_build_array((x."total")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
        and (v_after is null or (x."total", x."id") < ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."total" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."invoices" x
      where x."tenant_id" = page_invoices.tenant
        and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or ((x."company_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."company_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '')) or (x."contact_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and x."contact_id"::text = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."number"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."page_invoices"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."page_invoices"(uuid, jsonb)
  to authenticated, service_role;

-- One invoice with its lines and payments, or INVOICE_NOT_FOUND when the caller
-- can't read it.
create or replace function "better_supabase"."get_invoice" (
  invoice_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_json jsonb;
begin
  select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) into v_json from "better_supabase"."invoices" x
  where x."id" = get_invoice.invoice_id and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false));
  if v_json is null then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return v_json;
end;
$$;

revoke execute on function "better_supabase"."get_invoice"(uuid) from public, anon;

grant execute on function "better_supabase"."get_invoice"(uuid) to authenticated, service_role;

-- A tenant's invoices of one record, such as a company's, newest first, for the
-- record page. Without a company or contact column it reads nothing.
create or replace function "better_supabase"."list_invoices_for_subject" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  page_size    integer default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_invoices_for_subject.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created desc, z.id desc)
    from (
      select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) as item, x."created_at" as created, x."id" as id
      from "better_supabase"."invoices" x
      where x."tenant_id" = list_invoices_for_subject.tenant
        and ((x."company_type" = list_invoices_for_subject.subject_type and x."company_id"::text = list_invoices_for_subject.subject_id) or (x."contact_type" = list_invoices_for_subject.subject_type and x."contact_id"::text = list_invoices_for_subject.subject_id))
      order by x."created_at" desc, x."id" desc
      limit least(greatest(coalesce(list_invoices_for_subject.page_size, 50), 1), 200)
    ) z
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."list_invoices_for_subject"(uuid, text, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_invoices_for_subject"(uuid, text, text, integer)
  to authenticated, service_role;

-- A draft credit note against an issued invoice: its lines, or the given
-- lines for a partial credit. Issue it to apply it. fixed_number: during an
-- import (better_supabase.import_run()), a historical credit note number; the
-- credit note is then issued at once on issued_on (today by default) with that
-- number. NUMBER_FIXED_FORBIDDEN outside an import.

create or replace function "better_supabase"."credit_invoice" (
  invoice      uuid,
  lines        jsonb,
  note         text,
  fixed_number text  default null,
  issued_on    date  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
  perform "better_supabase".emit_event('invoice.created', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.created:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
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
$$;

revoke execute
  on function "better_supabase"."credit_invoice"(uuid, jsonb, text, text, date)
  from public, anon;

grant execute
  on function "better_supabase"."credit_invoice"(uuid, jsonb, text, text, date)
  to authenticated, service_role;

-- Voids an invoice without payments: a draft, or an issued one sent in
-- error. Its number stays taken. Needs invoices.manage. The reason and actor
-- go to the state machine's history.

-- @bsb-human-only
create or replace function "better_supabase"."void_invoice" (
  invoice uuid,
  reason  text,
  actor   jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_original "better_supabase"."invoices";
  v_issued boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = void_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.manage' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not void this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = void_invoice.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'issued') or v_row."paid_total" <> 0 or v_row."credited_total" <> 0 then
    raise exception 'an invoice with payments or credits is credited, not voided' using errcode = '55000', hint = 'INVOICE_NOT_VOIDABLE';
  end if;
  v_issued := v_row."status" = 'issued';
  if void_invoice.actor is not null then
    if jsonb_typeof(void_invoice.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(void_invoice.actor ->> 'ip', '')::inet, nullif(void_invoice.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(void_invoice.actor::text, '') else coalesce(nullif(void_invoice.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  perform set_config('better_supabase.transition_reason', coalesce(nullif(trim(void_invoice.reason), ''), ''), true);
  update "better_supabase"."invoices" x set "status" = 'void', "voided_at" = now(),
    "void_reason" = nullif(trim(void_invoice.reason), ''), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  if v_issued and v_row."kind" = 'credit_note' and v_row."original_id" is not null then
    update "better_supabase"."invoices" x set "credited_total" = greatest(x."credited_total" - v_row."total", 0), "updated_at" = now()
    where x."id" = v_row."original_id"
    returning * into v_original;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + 0),
    "updated_at" = now()
  where x."id" = v_original."id"
  returning * into v_original;
  if v_original."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_original."id"
    returning * into v_original;
  end if;
  end if;
  perform "better_supabase"."accounting_reverse_source"(v_row."tenant_id", 'invoice', v_row."id"::text);
  perform "better_supabase"."accounting_reverse_source"(v_row."tenant_id", 'invoice_charge', c."id"::text)
  from "better_supabase"."invoice_charges" c where c."invoice_id" = v_row."id";
  perform set_config('better_supabase.transition_reason', '', true);
  perform "better_supabase".emit_event('invoice.voided', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reason', v_row."void_reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.voided:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.voided',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice voided',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reason', v_row."void_reason"),
    idempotency_key => 'invoice.voided:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."void_invoice"(uuid, text, jsonb) from public, anon;

grant execute
  on function "better_supabase"."void_invoice"(uuid, text, jsonb)
  to authenticated, service_role;

-- Writes an open invoice off as uncollectible. Needs invoices.manage. The
-- reason and actor go to the state machine's history.

-- @bsb-human-only
create or replace function "better_supabase"."write_off_invoice" (
  invoice uuid,
  reason  text  default null,
  actor   jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if write_off_invoice.actor is not null then
    if jsonb_typeof(write_off_invoice.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(write_off_invoice.actor ->> 'ip', '')::inet, nullif(write_off_invoice.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(write_off_invoice.actor::text, '') else coalesce(nullif(write_off_invoice.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  select * into v_row from "better_supabase"."invoices" x where x."id" = write_off_invoice.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.manage' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not write off this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  perform set_config('better_supabase.transition_reason', coalesce(nullif(trim(write_off_invoice.reason), ''), ''), true);
  update "better_supabase"."invoices" x set "status" = 'uncollectible', "updated_at" = now()
  where x."id" = write_off_invoice.invoice and x."status" in ('issued', 'partially_paid')
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'only an open invoice you can manage is written off' using errcode = '55000', hint = 'INVOICE_NOT_OPEN';
  end if;
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_write_off', v_row."id"::text);
  end if;
  perform set_config('better_supabase.transition_reason', '', true);
  perform "better_supabase".emit_event('invoice.uncollected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'reason', nullif(trim(write_off_invoice.reason), '')), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.uncollected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.uncollected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice uncollected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'reason', nullif(trim(write_off_invoice.reason), '')),
    idempotency_key => 'invoice.uncollected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."write_off_invoice"(uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."write_off_invoice"(uuid, text, jsonb)
  to authenticated, service_role;

-- Reverses a recorded payment. The reason and actor go to the state machine's
-- history. Accounting books the reversal as an invoice_payment_reversal keyed
-- by the reversal, which reverses the payment's entry.

create or replace function "better_supabase"."reverse_invoice_payment" (
  payment uuid,
  reason  text  default null,
  actor   jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_meta jsonb;
  v_amount bigint;
  v_reversal uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select y."metadata" into v_meta from "better_supabase"."ledger_transactions" y
  where y."id" = reverse_invoice_payment.payment and y."reference_type" = 'invoices';
  select * into v_row from "better_supabase"."invoices" x where x."id" = (v_meta ->> 'invoiceId')::uuid and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.manage' end), false)) for update;
  if v_meta is null or v_row."id" is null then
    raise exception 'no such payment on an invoice you can manage' using errcode = 'P0002', hint = 'INVOICE_PAYMENT_NOT_FOUND';
  end if;
  if coalesce(v_meta ->> 'method', '') = any ('{stripe,order}'::text[]) then
    raise exception 'a payment provider''s payment is refunded through the provider, not reversed' using errcode = '55000', hint = 'INVOICE_PAYMENT_PROVIDER';
  end if;
  if (v_meta ->> 'reversal')::boolean is true
    or exists (select 1 from "better_supabase"."ledger_transactions" y where y."reverses" = reverse_invoice_payment.payment) then
    raise exception 'this payment is a reversal or is already reversed' using errcode = 'PT409', hint = 'INVOICE_PAYMENT_REVERSED';
  end if;
  perform 1 from "better_supabase"."ledger_accounts" a where a."holder_type" = 'invoice_party' and a."managed_by" = 'invoices'
    and a."id" in (select e."account_id" from "better_supabase"."ledger_entries" e where e."transaction_id" = reverse_invoice_payment.payment and e."amount" < 0)
  for update;
  if exists (
    select 1 from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = reverse_invoice_payment.payment and e."amount" < 0
      and a."holder_type" = 'invoice_party' and a."managed_by" = 'invoices'
      and coalesce(-(select sum(o."amount") from "better_supabase"."ledger_entries" o where o."account_id" = a."id"), 0) < -e."amount"
  ) then
    raise exception 'the party doesn''t have this much credit in the invoice''s currency' using errcode = '23514', hint = 'INVOICE_CREDIT_INSUFFICIENT';
  end if;
  if reverse_invoice_payment.actor is not null then
    if jsonb_typeof(reverse_invoice_payment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(reverse_invoice_payment.actor ->> 'ip', '')::inet, nullif(reverse_invoice_payment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(reverse_invoice_payment.actor::text, '') else coalesce(nullif(reverse_invoice_payment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  perform set_config('better_supabase.transition_reason', coalesce(nullif(trim(reverse_invoice_payment.reason), ''), ''), true);
  v_amount := coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), 0);
  v_reversal := "better_supabase"."ledger_post"(v_row."tenant_id", 'invoice.payment_reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = reverse_invoice_payment.payment),
    'invoices', v_row."id"::text, null, null, null,
    (select y."metadata" from "better_supabase"."ledger_transactions" y where y."id" = reverse_invoice_payment.payment) || jsonb_strip_nulls(jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_invoice_payment.reason), ''))),
    reverse_invoice_payment.payment);
  v_amount := v_amount - coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), 0);
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + (-v_amount)),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase"."accounting_post_source"('invoice_payment_reversal', v_reversal::text);
  perform set_config('better_supabase.transition_reason', '', true);
  perform "better_supabase".emit_event('invoice.payment_reversed', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', reverse_invoice_payment.payment, 'reversalId', v_reversal, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'reason', nullif(trim(reverse_invoice_payment.reason), '')), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.payment_reversed:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.payment_reversed',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice payment_reversed',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', reverse_invoice_payment.payment, 'reversalId', v_reversal, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'reason', nullif(trim(reverse_invoice_payment.reason), '')),
    idempotency_key => 'invoice.payment_reversed:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."reverse_invoice_payment"(uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."reverse_invoice_payment"(uuid, text, jsonb)
  to authenticated, service_role;

-- Derives an issued invoice's status from its ledger payments, imported
-- allocations and issued credit notes, the way the payment
-- and credit functions do, and returns the invoice. Apps call it after changing
-- payments or credit notes outside those functions, instead of writing the
-- status. The paid total never drops below the stored one, which an import's
-- row settlement writes without a posting. A draft, void or uncollectible invoice keeps
-- its status but gets the totals. invoice.paid is recorded only for an invoice
-- that was never paid before. Needs invoices.manage (invoices.purchase for a
-- purchase invoice).
create or replace function "better_supabase"."recompute_invoice_status" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_was text;
  v_paid_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = recompute_invoice_status.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.manage' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not recompute this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = recompute_invoice_status.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  v_was := v_row."status"::text;
  v_paid_at := v_row."paid_at";
  update "better_supabase"."invoices" x set "credited_total" = coalesce((
      select sum(y."total") from "better_supabase"."invoices" y
      where y."original_id" = x."id" and y."kind" = 'credit_note' and y."status" not in ('draft', 'void')
    ), 0)
  where x."id" = v_row."id"
  returning * into v_row;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(x."paid_total", coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0) + coalesce((select sum(b."amount") from "better_supabase"."invoice_allocations" b where b."invoice_id" = x."id" and b."source" = 'import' and b."unallocated_at" is null), 0)),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_row."status" = 'paid' and v_was <> 'paid' and v_paid_at is null then
    perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.paid:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  end if;
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."recompute_invoice_status"(uuid) from public, anon;

grant execute
  on function "better_supabase"."recompute_invoice_status"(uuid)
  to authenticated, service_role;

-- Adds a charge on top of an issued invoice's total, such as collection
-- costs or a late fee, in the invoice's currency. It raises the balance, so
-- a paid invoice is open again until the charge is paid too. fields: the
-- charge's extra columns (columns your schema files add). actor: who added it,
-- for the state machine's history.
create or replace function "better_supabase"."create_invoice_charge" (
  invoice     uuid,
  amount      bigint,
  currency    text,
  description text,
  actor       jsonb  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_charge uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = create_invoice_charge.invoice;
  if v_row."id" is null or (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when v_row."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))) is not true then
    if v_row."id" is not null and (((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'invoices.read'), false)) or better_supabase.row_visible('"better_supabase"."invoices"'::regclass, 'id', v_row."id")) then
      raise exception 'you may not charge this invoice' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
    end if;
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = create_invoice_charge.invoice for update;
  if not found then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."kind" <> 'invoice' or v_row."status" not in ('issued', 'partially_paid', 'paid') then
    raise exception 'only an issued invoice takes charges' using errcode = '55000', hint = 'INVOICE_NOT_CHARGEABLE';
  end if;
  if coalesce(create_invoice_charge.amount, 0) <= 0 then
    raise exception 'a charge has a positive amount' using errcode = '22023', hint = 'INVOICE_CHARGE_INVALID';
  end if;
  if upper(create_invoice_charge.currency) is distinct from v_row."currency" then
    raise exception 'a charge must be in the invoice''s currency' using errcode = '22023', hint = 'INVOICE_CURRENCY_MISMATCH';
  end if;
  if create_invoice_charge.actor is not null then
    if jsonb_typeof(create_invoice_charge.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(create_invoice_charge.actor ->> 'ip', '')::inet, nullif(create_invoice_charge.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(create_invoice_charge.actor::text, '') else coalesce(nullif(create_invoice_charge.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  insert into "better_supabase"."invoice_charges" ("tenant_id", "invoice_id", "amount", "currency", "description", "created_by")
  values (v_row."tenant_id", v_row."id", create_invoice_charge.amount, v_row."currency", nullif(trim(create_invoice_charge.description), ''), auth.uid())
  returning "id" into v_charge;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_charge', v_charge::text);
  end if;
  perform "better_supabase".emit_event('invoice.charged', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'chargeId', v_charge, 'amount', create_invoice_charge.amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.charged:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.charged',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice charged',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'chargeId', v_charge, 'amount', create_invoice_charge.amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.charged:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."create_invoice_charge"(uuid, bigint, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."create_invoice_charge"(uuid, bigint, text, text, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."delete_invoice_charge" (
  charge uuid,
  actor  jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_amount bigint;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x.* into v_row from "better_supabase"."invoices" x join "better_supabase"."invoice_charges" c on c."invoice_id" = x."id"
  where c."id" = delete_invoice_charge.charge and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false))
  for update of x;
  if v_row."id" is null then
    raise exception 'no such charge on an invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_CHARGE_NOT_FOUND';
  end if;
  if v_row."status" not in ('issued', 'partially_paid', 'paid') then
    raise exception 'only an issued invoice changes its charges' using errcode = '55000', hint = 'INVOICE_NOT_CHARGEABLE';
  end if;
  if delete_invoice_charge.actor is not null then
    if jsonb_typeof(delete_invoice_charge.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(delete_invoice_charge.actor ->> 'ip', '')::inet, nullif(delete_invoice_charge.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(delete_invoice_charge.actor::text, '') else coalesce(nullif(delete_invoice_charge.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  delete from "better_supabase"."invoice_charges" c where c."id" = delete_invoice_charge.charge
  returning c."amount" into v_amount;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase"."accounting_reverse_source"(v_row."tenant_id", 'invoice_charge', delete_invoice_charge.charge::text);
  perform "better_supabase".emit_event('invoice.charge_removed', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'chargeId', delete_invoice_charge.charge, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.charge_removed:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.charge_removed',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice charge_removed',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'chargeId', delete_invoice_charge.charge, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.charge_removed:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."delete_invoice_charge"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."delete_invoice_charge"(uuid, jsonb)
  to authenticated, service_role;

-- What a tenant is owed in one currency on as_of, by days past due:
-- not yet due, 1 to 30, 31 to 60, 61 to 90 and over 90. Amounts are text.
-- direction: sales (what customers owe) or purchase (what it owes suppliers).

create or replace function "better_supabase"."invoice_aging" (
  tenant    uuid,
  currency  text,
  as_of     date,
  direction text default 'sales'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with open as (
    select (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") as balance, coalesce(invoice_aging.as_of, current_date) - x."due_on" as late
    from "better_supabase"."invoices" x
    where x."tenant_id" = invoice_aging.tenant and x."currency" = upper(invoice_aging.currency)
      and x."kind" = 'invoice' and x."status" in ('issued', 'partially_paid') and x."direction" = coalesce(invoice_aging.direction, 'sales')
  )
  select jsonb_build_object(
    'currency', upper(invoice_aging.currency),
    'current', coalesce(sum(balance) filter (where late <= 0), 0)::text,
    'days1To30', coalesce(sum(balance) filter (where late between 1 and 30), 0)::text,
    'days31To60', coalesce(sum(balance) filter (where late between 31 and 60), 0)::text,
    'days61To90', coalesce(sum(balance) filter (where late between 61 and 90), 0)::text,
    'over90', coalesce(sum(balance) filter (where late > 90), 0)::text,
    'outstanding', coalesce(sum(balance), 0)::text,
    'overdueCount', count(*) filter (where late > 0)
  )
  from open
$$;

revoke execute
  on function "better_supabase"."invoice_aging"(uuid, text, date, text)
  from public, anon;

grant execute
  on function "better_supabase"."invoice_aging"(uuid, text, date, text)
  to authenticated, service_role;

-- An invoice from an accepted quote. With deposit_bps (2000 for 20%) it is
-- a deposit invoice for that share of the quote, and with deposit_amount
-- one for that amount, tax included; without, the full invoice,
-- which subtracts the deposits already issued, one line per deposit and tax
-- rate described by deposit_description ({identifier} is the deposit's,
-- {date} its issue date), and is made once per quote. A deduction is the
-- deposit's own breakdown per rate, less its credit notes: its tax lines, else
-- what invoice_totals_by_rate counts.
-- The quote's document discount stays on the invoice's header.

create or replace function "better_supabase"."invoice_from_quote" (
  quote               uuid,
  deposit_bps         integer,
  deposit_amount      bigint  default null,
  deposit_description text    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
    with deposits as (
      select d."id" as id, d."identifier" as identifier, to_char(d."issued_on", 'YYYY-MM-DD') as issued
      from "better_supabase"."invoices" d where d."origin_type" = 'quote' and d."origin_id"::text = v_quote."id"::text and (d."deposit_bps" is not null or d."deposit_amount" is not null) and d."status" not in ('draft', 'void') and d."archived_at" is null and not (d."total" > 0 and d."credited_total" >= d."total")
    ), amounts as (
      select e.id as deposit, y.rate, sum(y.net)::bigint as net, sum(y.tax)::bigint as tax
      from deposits e
      cross join lateral (
        select tl."tax_rate_bps" as rate, 1 * sum(tl."net") as net, 1 * sum(tl."tax") as tax
        from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = e.id
        group by 1
        union all
        select w.rate, w.net, w.tax from (select (g ->> 'rate')::integer as rate, 1 * sum((g ->> 'net')::bigint) as net, 1 * sum((g ->> 'tax')::bigint) as tax
        from jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(e.id) -> 'groups') g
        group by 1) w where not exists (select 1 from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = e.id)
        union all
        select k.rate, k.net, k.tax
        from "better_supabase"."invoices" c
        cross join lateral (select tl."tax_rate_bps" as rate, -1 * sum(tl."net") as net, -1 * sum(tl."tax") as tax
        from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = c."id"
        group by 1
        union all
        select w.rate, w.net, w.tax from (select (g ->> 'rate')::integer as rate, -1 * sum((g ->> 'net')::bigint) as net, -1 * sum((g ->> 'tax')::bigint) as tax
        from jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(c."id") -> 'groups') g
        group by 1) w where not exists (select 1 from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = c."id")) k
        where c."original_id" = e.id and c."kind" = 'credit_note' and c."status" not in ('draft', 'void')
      ) y
      group by 1, 2
    )
    select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', replace(replace(coalesce(nullif(trim(invoice_from_quote.deposit_description), ''), 'Deposit {identifier}'), '{identifier}', coalesce(e.identifier, '')), '{date}', coalesce(e.issued, '')), 'quantity', 1,
        'unitAmount', (-(case when v_quote."prices_include_tax" then a.net + a.tax else a.net end))::text, 'taxRateBps', a.rate) order by e.identifier, a.rate), '[]'::jsonb)
      into v_lines
    from amounts a join deposits e on e.id = a.deposit
    where a.net <> 0 or a.tax <> 0;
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
$$;

revoke execute
  on function "better_supabase"."invoice_from_quote"(uuid, integer, bigint, text)
  from public, anon;

grant execute
  on function "better_supabase"."invoice_from_quote"(uuid, integer, bigint, text)
  to authenticated, service_role;

-- The three-way match of a purchase bill: each product line against its
-- purchase order line (by variant) and what was received. A variant billed
-- beyond what arrived, across the order's bills, is a quantity variance; a
-- line whose amount differs from the order's unit cost by more than
-- options.matchTolerance (100 basis points or 500 minor units, whichever
-- is larger) is a price variance; nothing received is not_received. The
-- worst line decides. A bill without a purchase order is not_applicable.
create or replace function "better_supabase"."invoice_match_result" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_result jsonb;
begin
  select * into v_row from "better_supabase"."invoices" x where x."id" = invoice_match_result.invoice;
  if v_row."purchase_order_id" is null then
    return jsonb_build_object('invoiceId', v_row."id", 'currency', v_row."currency", 'purchaseOrderId', null, 'status', 'not_applicable', 'lines', '[]'::jsonb);
  end if;
  with billed as (
    select il."parent_id" as bill, (il."product_id")::text as variant, sum(il."quantity") as quantity,
      sum(case when b."prices_include_tax" then round((round(il."quantity" * il."unit_amount") - (round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0) + sign(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)) * least(abs(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)), coalesce(il."discount_amount", 0)))) * 10000.0 / (10000 + il."tax_rate_bps")) else round(il."quantity" * il."unit_amount") - (round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0) + sign(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)) * least(abs(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)), coalesce(il."discount_amount", 0))) end) as net
    from "better_supabase"."invoice_lines" il join "better_supabase"."invoices" b on b."id" = il."parent_id"
    where b."purchase_order_id" = v_row."purchase_order_id" and b."direction" = 'purchase'
      and b."kind" = 'invoice' and (b."id" = v_row."id" or b."status" in ('issued', 'partially_paid', 'paid'))
      and il."product_id" is not null
    group by 1, 2
  ),
  ordered as (
    select y."variant_id"::text as variant, sum(y."quantity_ordered") as ordered, sum(y."quantity_received") as received,
      sum(y."quantity_ordered" * y."unit_cost") / nullif(sum(y."quantity_ordered"), 0) as unit_cost
    from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = v_row."purchase_order_id"
    group by 1
  ),
  checked as (
    select x.variant, x.quantity, x.net, coalesce(o.ordered, 0) as ordered, coalesce(o.received, 0) as received,
      round(x.quantity * coalesce(o.unit_cost, 0)) as expected,
      (select coalesce(sum(e.quantity), 0) from billed e where e.variant = x.variant) as billed_total
    from billed x left join ordered o on o.variant = x.variant
    where x.bill = v_row."id"
  ),
  rated as (
    select c.*, case
      when c.received <= 0 then 'not_received'
      when c.billed_total > c.received then 'quantity_variance'
      when abs(c.net - c.expected) > greatest(round(c.expected * 100 / 10000.0), 500) then 'price_variance'
      else 'matched' end as status
    from checked c
  )
  select jsonb_build_object('invoiceId', v_row."id", 'currency', v_row."currency", 'purchaseOrderId', v_row."purchase_order_id",
    'status', coalesce((select r.status from rated r order by array_position(array['not_received', 'quantity_variance', 'price_variance', 'matched'], r.status) limit 1), 'matched'),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('variantId', r.variant, 'quantity', r.quantity::text, 'billedQuantity', r.billed_total::text,
      'orderedQuantity', r.ordered::text, 'receivedQuantity', r.received::text, 'amount', r.net::bigint::text, 'expectedAmount', r.expected::bigint::text, 'status', r.status) order by r.variant) from rated r), '[]'::jsonb))
  into v_result;
  return v_result;
end;
$$;

revoke all
  on function "better_supabase"."invoice_match_result"(uuid)
  from public, anon, authenticated;

-- Runs the three-way match of a purchase bill the caller can read and
-- records invoice.match_checked with its result.
create or replace function "better_supabase"."purchase_bill_match" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_result jsonb;
begin
  select * into v_row from "better_supabase"."invoices" x
  where x."id" = purchase_bill_match.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false));
  if v_row."id" is null then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_row."direction" <> 'purchase' or (v_row."kind" = 'invoice') is not true then
    raise exception 'only a purchase bill is matched' using errcode = '22023', hint = 'INVOICE_NOT_PURCHASE_BILL';
  end if;
  v_result := "better_supabase"."invoice_match_result"(v_row."id");
  perform "better_supabase".emit_event('invoice.match_checked', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'purchaseOrderId', v_row."purchase_order_id", 'status', v_result ->> 'status'), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.match_checked:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  return v_result;
end;
$$;

revoke execute on function "better_supabase"."purchase_bill_match"(uuid) from public, anon;

grant execute
  on function "better_supabase"."purchase_bill_match"(uuid)
  to authenticated, service_role;

-- A party's unallocated payments, per currency: what record_party_payment
-- kept as credit, less what apply_party_credit drew on.
create or replace function "better_supabase"."list_party_credits" (
  tenant   uuid,
  party_id text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_party_credits.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('currency', a."unit", 'amount', coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = a."id"), 0)::text) order by a."unit")
    from "better_supabase"."ledger_accounts" a
    where a."tenant_id" = list_party_credits.tenant and a."managed_by" = 'invoices'
      and a."holder_type" = 'invoice_party' and a."holder_id" = list_party_credits.party_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."list_party_credits"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."list_party_credits"(uuid, text)
  to authenticated, service_role;

-- Records one payment from a party over several of its invoices.
-- allocations: [{ invoiceId, amount }], each recorded as a payment of that
-- invoice with the reference "<reference>/<invoiceId>". What the allocations
-- leave over becomes the party's credit in the payment's currency. The
-- reference is required and unique per organization, so recording the same
-- payment twice adds it once.
create or replace function "better_supabase"."record_party_payment" (
  tenant      uuid,
  party_id    text,
  amount      bigint,
  currency    text,
  allocations jsonb,
  received_on date,
  reference   text,
  method      text   default null,
  note        text   default null,
  actor       jsonb  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_currency text := upper(record_party_payment.currency);
  v_reference text := nullif(trim(record_party_payment.reference), '');
  v_allocations jsonb := coalesce(record_party_payment.allocations, '[]'::jsonb);
  v_paid_at timestamptz := coalesce(record_party_payment.received_on::timestamptz, now());
  v_allocated bigint := 0;
  v_remainder bigint;
  v_alloc record;
  v_row "better_supabase"."invoices";
  v_credit uuid;
  v_key text;
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', record_party_payment.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to record payments in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if nullif(trim(record_party_payment.party_id), '') is null or length(record_party_payment.party_id) > 150 then
    raise exception 'a party id is a non-empty text of at most 150 characters' using errcode = '22023', hint = 'INVOICE_PARTY_INVALID';
  end if;
  if coalesce(record_party_payment.amount, 0) <= 0 then
    raise exception 'a party payment has a positive amount' using errcode = '22023', hint = 'INVOICE_PAYMENT_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is a three-letter ISO 4217 code' using errcode = '22023', hint = 'INVOICE_CURRENCY_INVALID';
  end if;
  if v_reference is null then
    raise exception 'a party payment needs a reference, such as the bank transaction id' using errcode = '22023', hint = 'INVOICE_PAYMENT_REFERENCE_REQUIRED';
  end if;
  if jsonb_typeof(v_allocations) <> 'array' or exists (
    select 1 from jsonb_array_elements(v_allocations) x
    where jsonb_typeof(x.value) <> 'object'
      or coalesce(x.value ->> 'invoiceId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(x.value ->> 'amount', '') !~ '^[0-9]{1,18}$'
      or (x.value ->> 'amount')::bigint = 0
  ) or (
    select count(*) <> count(distinct x.value ->> 'invoiceId') from jsonb_array_elements(v_allocations) x
  ) then
    raise exception 'allocations is an array of { invoiceId, amount } with a positive amount, one per invoice' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  select coalesce(sum((x.value ->> 'amount')::bigint), 0) into v_allocated from jsonb_array_elements(v_allocations) x;
  if v_allocated > record_party_payment.amount then
    raise exception 'the allocations add up to more than the payment' using errcode = '23514', hint = 'INVOICE_ALLOCATIONS_TOO_LARGE';
  end if;
  if record_party_payment.actor is not null then
    if jsonb_typeof(record_party_payment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(record_party_payment.actor ->> 'ip', '')::inet, nullif(record_party_payment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(record_party_payment.actor::text, '') else coalesce(nullif(record_party_payment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  for v_alloc in
    select (x.value ->> 'invoiceId')::uuid as invoice, (x.value ->> 'amount')::bigint as amount
    from jsonb_array_elements(v_allocations) with ordinality x
    order by x.ordinality
  loop
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_alloc.invoice and x."tenant_id" = record_party_payment.tenant
      and (x."company_id"::text = record_party_payment.party_id or x."contact_id"::text = record_party_payment.party_id) and x."direction" = 'sales';
    if v_row."id" is null then
      raise exception 'an allocation names no invoice of this party' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
    if v_alloc.amount > (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total") and not exists (
      select 1 from "better_supabase"."ledger_transactions" y
      where y."tenant_id" = v_row."tenant_id" and y."idempotency_key" = 'invoice-payment:' || (v_reference || '/' || v_alloc.invoice::text)
    ) then
      raise exception 'an allocation is more than the invoice''s balance; keep the rest as credit' using errcode = '23514', hint = 'INVOICE_ALLOCATION_TOO_LARGE';
    end if;
    perform "better_supabase"."record_invoice_payment"(v_alloc.invoice, v_alloc.amount, v_currency, v_paid_at,
      record_party_payment.method, v_reference || '/' || v_alloc.invoice::text,
      record_party_payment.note, record_party_payment.actor, null);
  end loop;
  v_remainder := record_party_payment.amount - v_allocated;
  v_key := 'invoice-party-payment:' || v_reference;
  if v_remainder > 0 then
    select y."id" into v_credit from "better_supabase"."ledger_transactions" y
    where y."tenant_id" = record_party_payment.tenant and y."idempotency_key" = v_key;
    if v_credit is null then
      v_credit := "better_supabase"."ledger_post"(record_party_payment.tenant, 'invoice.party_payment',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(record_party_payment.tenant, 'cash', 'invoices:cash:' || v_currency,
      'Invoice payments ' || v_currency, v_currency, 0::smallint, null, null,
      null, true, 'invoices.read', 'invoices', null), 'amount', v_remainder),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(record_party_payment.tenant, 'credit', 'invoices:credit:' || record_party_payment.party_id || ':' || v_currency,
      'Credit ' || record_party_payment.party_id || ' ' || v_currency, v_currency, 0::smallint, 'invoice_party', record_party_payment.party_id,
      null, true, 'invoices.read', 'invoices', null), 'amount', -v_remainder)),
        'invoices', record_party_payment.party_id, null, v_key, v_paid_at,
        jsonb_strip_nulls(jsonb_build_object('partyId', record_party_payment.party_id, 'currency', v_currency,
          'method', record_party_payment.method, 'reference', v_reference, 'note', nullif(trim(record_party_payment.note), ''))));
      if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_party_payment', v_credit::text);
  end if;
    end if;
  end if;
  return jsonb_build_object(
    'partyId', record_party_payment.party_id,
    'currency', v_currency,
    'amount', record_party_payment.amount::text,
    'allocated', v_allocated::text,
    'credited', v_remainder::text,
    'creditTransactionId', v_credit,
    'credit', coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = record_party_payment.tenant and a."code" = 'invoices:credit:' || record_party_payment.party_id || ':' || v_currency)), 0)::text
  );
end;
$$;

revoke execute
  on function
    "better_supabase"."record_party_payment"(uuid, text, bigint, text, jsonb, date, text, text,
    text, jsonb)
  from public, anon;

grant execute
  on function
    "better_supabase"."record_party_payment"(uuid, text, bigint, text, jsonb, date, text, text,
    text, jsonb)
  to authenticated, service_role;

-- Pays part or all of an open invoice from its party's credit in the
-- invoice's currency, as a ledger transaction from the receivable to the
-- credit account. It shows among the invoice's payments with method credit,
-- and accounting books it as an invoice_credit_application.
create or replace function "better_supabase"."apply_party_credit" (
  party_id text,
  invoice  uuid,
  amount   bigint,
  actor    jsonb  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_account uuid;
  v_payment uuid;
  v_was text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = apply_party_credit.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false)) for update;
  if v_row."id" is null then
    raise exception 'no such invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if not (v_row."company_id"::text = apply_party_credit.party_id or v_row."contact_id"::text = apply_party_credit.party_id) then
    raise exception 'the invoice isn''t this party''s' using errcode = '22023', hint = 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_row."kind" <> 'invoice' or v_row."status" not in ('issued', 'partially_paid') or v_row."direction" <> 'sales' then
    raise exception 'only an open sales invoice takes credit' using errcode = '55000', hint = 'INVOICE_NOT_PAYABLE';
  end if;
  if coalesce(apply_party_credit.amount, 0) <= 0 then
    raise exception 'credit is applied in a positive amount' using errcode = '22023', hint = 'INVOICE_PAYMENT_INVALID';
  end if;
  if apply_party_credit.amount > (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total") then
    raise exception 'the amount is more than the invoice''s balance' using errcode = '23514', hint = 'INVOICE_CREDIT_TOO_LARGE';
  end if;
  select a."id" into v_account from "better_supabase"."ledger_accounts" a
  where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoices:credit:' || apply_party_credit.party_id || ':' || v_row."currency"
  for update;
  if v_account is null or apply_party_credit.amount > coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = v_account), 0) then
    raise exception 'the party doesn''t have this much credit in the invoice''s currency' using errcode = '23514', hint = 'INVOICE_CREDIT_INSUFFICIENT';
  end if;
  if apply_party_credit.actor is not null then
    if jsonb_typeof(apply_party_credit.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(apply_party_credit.actor ->> 'ip', '')::inet, nullif(apply_party_credit.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(apply_party_credit.actor::text, '') else coalesce(nullif(apply_party_credit.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  v_was := v_row."status";
  v_payment := "better_supabase"."ledger_post"(v_row."tenant_id", 'invoice.credit_applied',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'receivable',
      'invoice:' || v_row."id"::text, 'Receivable ' || coalesce(v_row."identifier", v_row."id"::text),
      v_row."currency"::text, 0::smallint, 'invoices', v_row."id"::text,
      null, true, 'invoices.read', 'invoices', null), 'amount', -apply_party_credit.amount),
      jsonb_build_object('account', v_account, 'amount', apply_party_credit.amount)),
    'invoices', v_row."id"::text, null, null, now(),
    jsonb_build_object('invoiceId', v_row."id", 'method', 'credit', 'partyId', apply_party_credit.party_id));
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_credit_application', v_payment::text);
  end if;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + apply_party_credit.amount),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase".emit_event('invoice.credit_applied', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', v_payment, 'partyId', apply_party_credit.party_id, 'amount', apply_party_credit.amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.credit_applied:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.credit_applied',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice credit_applied',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', v_payment, 'partyId', apply_party_credit.party_id, 'amount', apply_party_credit.amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.credit_applied:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  if v_row."status" = 'paid' and v_was <> 'paid' then
    perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.paid:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  end if;
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."apply_party_credit"(text, uuid, bigint, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."apply_party_credit"(text, uuid, bigint, jsonb)
  to authenticated, service_role;

-- Moves what a sales invoice was overpaid (after a credit note, for example)
-- to its party's credit in the invoice's currency, which apply_party_credit
-- and allocate_payment draw on. The payments stay on the invoice, so a
-- provider refund still finds them. The amount defaults to the whole
-- overpayment. The reference is required and unique per invoice, so repeating
-- a call releases once. reverse_invoice_payment undoes a release while the
-- party still has the credit.
create or replace function "better_supabase"."release_invoice_overpayment" (
  invoice   uuid,
  reference text,
  amount    bigint default null,
  actor     jsonb  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_reference text := nullif(trim(release_invoice_overpayment.reference), '');
  v_party text;
  v_key text;
  v_over bigint;
  v_amount bigint;
  v_release uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = release_invoice_overpayment.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.write' end), false)) for update;
  if v_row."id" is null then
    raise exception 'no such invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if v_reference is null then
    raise exception 'a release needs a reference, such as the id of the correction' using errcode = '22023', hint = 'INVOICE_PAYMENT_REFERENCE_REQUIRED';
  end if;
  v_key := 'invoice-overpayment:' || v_row."id"::text || ':' || v_reference;
  select y."id" into v_release from "better_supabase"."ledger_transactions" y where y."tenant_id" = v_row."tenant_id" and y."idempotency_key" = v_key;
  if v_release is not null then
    if exists (select 1 from "better_supabase"."ledger_transactions" y where y."reverses" = v_release) then
      raise exception 'this release was reversed; release the overpayment under a new reference' using errcode = '55000', hint = 'INVOICE_PAYMENT_REVERSED';
    end if;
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
  v_party := coalesce(v_row."company_id"::text, v_row."contact_id"::text);
  if v_party is null then
    raise exception 'the invoice names no party to keep the credit for' using errcode = '22023', hint = 'INVOICE_PARTY_INVALID';
  end if;
  if v_row."kind" <> 'invoice' or v_row."status" not in ('paid', 'credited') or v_row."direction" <> 'sales' then
    raise exception 'only a sales invoice that was paid more than it bills releases credit' using errcode = '55000', hint = 'INVOICE_NOT_OVERPAID';
  end if;
  if v_row."paid_total" > coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), 0) then
    raise exception 'an imported payment has no posting to release' using errcode = '55000', hint = 'INVOICE_PAYMENT_IMPORTED';
  end if;
  v_over := -(v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total");
  v_amount := coalesce(release_invoice_overpayment.amount, v_over);
  if v_over <= 0 then
    raise exception 'only a sales invoice that was paid more than it bills releases credit' using errcode = '55000', hint = 'INVOICE_NOT_OVERPAID';
  end if;
  if v_amount <= 0 then
    raise exception 'credit is released in a positive amount' using errcode = '22023', hint = 'INVOICE_PAYMENT_INVALID';
  end if;
  if v_amount > v_over then
    raise exception 'the amount is more than the invoice was overpaid' using errcode = '23514', hint = 'INVOICE_CREDIT_TOO_LARGE';
  end if;
  if release_invoice_overpayment.actor is not null then
    if jsonb_typeof(release_invoice_overpayment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(release_invoice_overpayment.actor ->> 'ip', '')::inet, nullif(release_invoice_overpayment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(release_invoice_overpayment.actor::text, '') else coalesce(nullif(release_invoice_overpayment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  v_release := "better_supabase"."ledger_post"(v_row."tenant_id", 'invoice.credit_released',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'receivable',
      'invoice:' || v_row."id"::text, 'Receivable ' || coalesce(v_row."identifier", v_row."id"::text),
      v_row."currency"::text, 0::smallint, 'invoices', v_row."id"::text,
      null, true, 'invoices.read', 'invoices', null), 'amount', v_amount),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'credit', 'invoices:credit:' || v_party || ':' || v_row."currency",
      'Credit ' || v_party || ' ' || v_row."currency", v_row."currency", 0::smallint, 'invoice_party', v_party,
      null, true, 'invoices.read', 'invoices', null), 'amount', -v_amount)),
    'invoices', v_row."id"::text, null, v_key, now(),
    jsonb_build_object('invoiceId', v_row."id", 'method', 'credit', 'partyId', v_party, 'reference', v_reference));
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_credit_application', v_release::text);
  end if;
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + (-v_amount)),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase".emit_event('invoice.credit_released', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', v_release, 'partyId', v_party, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.credit_released:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.credit_released',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice credit_released',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'paymentId', v_release, 'partyId', v_party, 'amount', v_amount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.credit_released:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."release_invoice_overpayment"(uuid, text, bigint, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."release_invoice_overpayment"(uuid, text, bigint, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."list_invoice_dunning_levels" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_invoice_dunning_levels.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('level', l."level", 'daysAfterDue', l."days_after_due", 'templateKey', l."template_key", 'textKey', l."text_key", 'fee', l."fee"::text, 'final', l."final") order by l."level") from "better_supabase"."invoice_dunning_levels" l where l."tenant_id" = list_invoice_dunning_levels.tenant), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."list_invoice_dunning_levels"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_invoice_dunning_levels"(uuid)
  to authenticated, service_role;

-- Replaces an organization's reminder levels. levels: [{ daysAfterDue,
-- templateKey, textKey, fee, final }], numbered 1, 2, ... in order, with daysAfterDue
-- rising. fee: minor units of the invoice's currency, added as a charge when
-- the level is reached. Only the last level can be final.
create or replace function "better_supabase"."set_invoice_dunning_levels" (
  tenant uuid,
  levels jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', set_invoice_dunning_levels.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to manage this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if jsonb_typeof(set_invoice_dunning_levels.levels) is distinct from 'array'
    or jsonb_array_length(set_invoice_dunning_levels.levels) > 20
    or exists (
      select 1 from jsonb_array_elements(set_invoice_dunning_levels.levels) with ordinality x
      where jsonb_typeof(x.value) <> 'object'
        or coalesce(x.value ->> 'daysAfterDue', '') !~ '^[0-9]{1,5}$'
        or length(coalesce(trim(x.value ->> 'templateKey'), '')) not between 1 and 200
        or length(coalesce(nullif(trim(x.value ->> 'textKey'), ''), 'x')) not between 1 and 200
        or coalesce(x.value ->> 'fee', '0') !~ '^[0-9]{1,18}$'
        or jsonb_typeof(coalesce(x.value -> 'final', 'false'::jsonb)) <> 'boolean'
        or ((x.value ->> 'final')::boolean is true and x.ordinality < jsonb_array_length(set_invoice_dunning_levels.levels))
    ) then
    raise exception 'levels is an array of at most 20 { daysAfterDue, templateKey, fee, final }, and only the last is final' using errcode = '22023', hint = 'INVOICE_DUNNING_LEVELS_INVALID';
  end if;
  if exists (
    select 1 from (
      select (x.value ->> 'daysAfterDue')::integer as days,
        lag((x.value ->> 'daysAfterDue')::integer) over (order by x.ordinality) as before
      from jsonb_array_elements(set_invoice_dunning_levels.levels) with ordinality x
    ) s where s.days <= s.before
  ) then
    raise exception 'each level comes more days after the due date than the one before' using errcode = '22023', hint = 'INVOICE_DUNNING_LEVELS_INVALID';
  end if;
  delete from "better_supabase"."invoice_dunning_levels" l where l."tenant_id" = set_invoice_dunning_levels.tenant;
  insert into "better_supabase"."invoice_dunning_levels" ("tenant_id", "level", "days_after_due", "template_key", "text_key", "fee", "final")
  select set_invoice_dunning_levels.tenant, x.ordinality, (x.value ->> 'daysAfterDue')::integer, trim(x.value ->> 'templateKey'),
    nullif(trim(x.value ->> 'textKey'), ''),
    coalesce((x.value ->> 'fee')::bigint, 0), coalesce((x.value ->> 'final')::boolean, false)
  from jsonb_array_elements(set_invoice_dunning_levels.levels) with ordinality x;
  return coalesce((select jsonb_agg(jsonb_build_object('level', l."level", 'daysAfterDue', l."days_after_due", 'templateKey', l."template_key", 'textKey', l."text_key", 'fee', l."fee"::text, 'final', l."final") order by l."level") from "better_supabase"."invoice_dunning_levels" l where l."tenant_id" = set_invoice_dunning_levels.tenant), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."set_invoice_dunning_levels"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."set_invoice_dunning_levels"(uuid, jsonb)
  to authenticated, service_role;

-- Raises each overdue invoice with a balance to its next reminder level (one
-- organization, or all), one level a run, so no reminder is skipped and each
-- level waits its gap after the one before. It adds the level's fee as a charge,
-- notifies who created the invoice and records invoice.dunning_escalated with
-- the level's template key, for a sink that sends the reminder. Each
-- organization's invoices go into one run (invoice_dunning_runs) with the
-- items picked per customer and a history row per invoice. Invoices paused
-- until today or later, and invoices handed over to collection, wait. Returns how many invoices moved up.
create or replace function "better_supabase"."run_invoice_dunning" (
  tenant uuid default null,
  as_of  date default null
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_today date := coalesce(run_invoice_dunning.as_of, current_date);
  v_row "better_supabase"."invoices";
  v_level "better_supabase"."invoice_dunning_levels";
  v_count integer := 0;
  v_run uuid;
  v_run_tenant uuid;
  v_claims text;
begin
  for v_row in
    select x.* from "better_supabase"."invoices" x
    where (run_invoice_dunning.tenant is null or x."tenant_id" = run_invoice_dunning.tenant)
      and x."kind" = 'invoice' and x."status" in ('issued', 'partially_paid') and x."direction" = 'sales'
      and x."due_on" < v_today
      and x."collection_status" is null
      and (x."dunning_paused_until" is null or x."dunning_paused_until" < v_today)
      and (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") > 0
      and exists (select 1 from "better_supabase"."invoice_dunning_levels" l where l."tenant_id" = x."tenant_id" and l."level" > x."dunning_level" and x."due_on" + l."days_after_due" <= v_today
      and (x."dunning_level" = 0 or x."dunning_at" is null
        or x."dunning_at"::date + (l."days_after_due" - coalesce((select p."days_after_due" from "better_supabase"."invoice_dunning_levels" p where p."tenant_id" = x."tenant_id" and p."level" = x."dunning_level"), 0)) <= v_today))
    order by x."tenant_id", x."due_on", x."id"
    for update of x skip locked
  loop
    select l.* into v_level from "better_supabase"."invoice_dunning_levels" l where l."tenant_id" = v_row."tenant_id" and l."level" > v_row."dunning_level" and v_row."due_on" + l."days_after_due" <= v_today
      and (v_row."dunning_level" = 0 or v_row."dunning_at" is null
        or v_row."dunning_at"::date + (l."days_after_due" - coalesce((select p."days_after_due" from "better_supabase"."invoice_dunning_levels" p where p."tenant_id" = v_row."tenant_id" and p."level" = v_row."dunning_level"), 0)) <= v_today) order by l."level" limit 1;
    update "better_supabase"."invoices" x set
      "dunning_level" = v_level."level",
      "dunning_at" = now(),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    if v_level."fee" > 0 then
      perform "better_supabase"."create_invoice_charge"(invoice => v_row."id", amount => v_level."fee", currency => v_row."currency"::text,
        description => 'Reminder fee, level ' || v_level."level");
      select * into v_row from "better_supabase"."invoices" x where x."id" = v_row."id";
    end if;
    if v_row."created_by" is not null then
      if better_supabase.import_run() is null then
        v_claims := current_setting('request.jwt.claims', true);
        perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
        perform "better_supabase"."notify"(jsonb_build_object(
        'type', 'invoice.dunning_escalated',
        'tenant', v_row."tenant_id",
        'actor', null,
        'subject_type', 'invoice',
        'subject_id', v_row."id"::text,
        'summary', coalesce(v_row."identifier", v_row."title") || ' reached reminder level ' || v_level."level",
        'recipients', to_jsonb(array[v_row."created_by"]),
        'key', 'invoice.dunning_escalated:' || v_row."id"::text || ':' || v_level."level",
        'data', jsonb_build_object('level', v_level."level", 'templateKey', v_level."template_key", 'final', v_level."final")
      ));
        perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      end if;
    end if;
    perform "better_supabase".emit_event('invoice.dunning_escalated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'level', v_level."level", 'templateKey', v_level."template_key", 'textKey', v_level."text_key", 'fee', v_level."fee"::text, 'final', v_level."final", 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'dueOn', v_row."due_on"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.dunning_escalated:' || v_row."id"::text || ':' || v_level."level", 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.dunning_escalated',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice dunning_escalated',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'level', v_level."level", 'templateKey', v_level."template_key", 'textKey', v_level."text_key", 'fee', v_level."fee"::text, 'final', v_level."final", 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'dueOn', v_row."due_on"),
    idempotency_key => 'invoice.dunning_escalated:' || v_row."id"::text || ':' || v_level."level"
  );

    if v_run is null or v_run_tenant is distinct from v_row."tenant_id" then
      insert into "better_supabase"."invoice_dunning_runs" ("tenant_id", "as_of", "created_by")
      values (v_row."tenant_id", v_today, auth.uid())
      returning "id" into v_run;
      v_run_tenant := v_row."tenant_id";
    end if;
    insert into "better_supabase"."invoice_dunning_run_items" ("tenant_id", "run_id", "party_id", "invoice_id", "level", "text_key", "template_key", "fee", "balance", "due_on")
    values (v_row."tenant_id", v_run, coalesce(v_row."company_id"::text, v_row."contact_id"::text), v_row."id", v_level."level", v_level."text_key", v_level."template_key", v_level."fee", (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total"), v_row."due_on");
    insert into "better_supabase"."invoice_dunning_history" ("tenant_id", "invoice_id", "run_id", "kind", "level", "text_key", "template_key", "fee", "balance")
    values (v_row."tenant_id", v_row."id", v_run, 'reminder', v_level."level", v_level."text_key", v_level."template_key", v_level."fee", (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total"));
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."run_invoice_dunning"(uuid, date)
  from public, anon, authenticated;

grant execute on function "better_supabase"."run_invoice_dunning"(uuid, date) to service_role;

-- Holds an invoice's reminders until a date, such as while the customer
-- disputes it; until null resumes them. reason: why, for the audit log.
create or replace function "better_supabase"."pause_invoice_dunning" (
  invoice uuid,
  until   date,
  reason  text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = pause_invoice_dunning.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.collect' end), false)) for update;
  if v_row."id" is null then
    raise exception 'no such invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if pause_invoice_dunning.until < current_date then
    raise exception 'a pause lasts until today or later' using errcode = '22023', hint = 'INVOICE_DUNNING_PAUSE_INVALID';
  end if;
  if length(pause_invoice_dunning.reason) > 2000 then
    raise exception 'a reason is at most 2000 characters' using errcode = '22023', hint = 'INVOICE_DUNNING_PAUSE_INVALID';
  end if;
  update "better_supabase"."invoices" x set
    "dunning_paused_until" = pause_invoice_dunning.until,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('invoice.dunning_paused', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'until', pause_invoice_dunning.until, 'reason', nullif(trim(pause_invoice_dunning.reason), '')), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.dunning_paused:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.dunning_paused',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice dunning_paused',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'until', pause_invoice_dunning.until, 'reason', nullif(trim(pause_invoice_dunning.reason), '')),
    idempotency_key => 'invoice.dunning_paused:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
  return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."pause_invoice_dunning"(uuid, date, text)
  from public, anon;

grant execute
  on function "better_supabase"."pause_invoice_dunning"(uuid, date, text)
  to authenticated, service_role;

-- The dunning runs of an organization, newest first: { id, asOf, items,
-- customers }.
create or replace function "better_supabase"."list_invoice_dunning_runs" (
  tenant uuid,
  max    integer default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_invoice_dunning_runs.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', z.id, 'asOf', z.as_of, 'createdAt', z.created_at, 'items', z.items, 'customers', z.customers) order by z.created_at desc)
    from (
      select a."id" as id, a."as_of" as as_of, a."created_at" as created_at,
        (select count(*) from "better_supabase"."invoice_dunning_run_items" x where x."run_id" = a."id") as items,
        (select count(distinct x."party_id") from "better_supabase"."invoice_dunning_run_items" x where x."run_id" = a."id") as customers
      from "better_supabase"."invoice_dunning_runs" a where a."tenant_id" = list_invoice_dunning_runs.tenant
      order by a."created_at" desc limit least(greatest(coalesce(list_invoice_dunning_runs.max, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."list_invoice_dunning_runs"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_invoice_dunning_runs"(uuid, integer)
  to authenticated, service_role;

-- The items a run picked, grouped by customer: [{ partyId, balance, fee,
-- items: [{ invoiceId, level, textKey, templateKey, fee, balance, dueOn }] }].
-- Amounts are text.
create or replace function "better_supabase"."list_invoice_dunning_run_items" (
  run uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  select a."tenant_id" into v_tenant from "better_supabase"."invoice_dunning_runs" a where a."id" = list_invoice_dunning_run_items.run;
  if v_tenant is null then
    raise exception 'no such dunning run' using errcode = 'P0002', hint = 'INVOICE_DUNNING_RUN_NOT_FOUND';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_tenant, 'invoices.read'), false)) then
    raise exception 'no such dunning run' using errcode = 'P0002', hint = 'INVOICE_DUNNING_RUN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('partyId', g.party, 'balance', g.balance::text, 'fee', g.fee::text, 'items', g.items) order by g.party nulls last)
    from (
      select x."party_id" as party, sum(x."balance") as balance, sum(x."fee") as fee,
        jsonb_agg(jsonb_build_object('invoiceId', x."invoice_id", 'level', x."level", 'textKey', x."text_key", 'templateKey', x."template_key",
          'fee', x."fee"::text, 'balance', x."balance"::text, 'dueOn', x."due_on") order by x."due_on", x."invoice_id") as items
      from "better_supabase"."invoice_dunning_run_items" x where x."run_id" = list_invoice_dunning_run_items.run
      group by x."party_id"
    ) g
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."list_invoice_dunning_run_items"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_invoice_dunning_run_items"(uuid)
  to authenticated, service_role;

-- What happened to an invoice in collections, oldest first: [{ kind
-- (reminder or handed_over), level, textKey, templateKey, fee, balance, note,
-- runId, at }].
create or replace function "better_supabase"."list_invoice_dunning_history" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoice_dunning_history.invoice;
  if v_tenant is null then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_tenant, 'invoices.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('kind', x."kind", 'level', x."level", 'textKey', x."text_key", 'templateKey', x."template_key",
      'fee', x."fee"::text, 'balance', x."balance"::text, 'note', x."note", 'runId', x."run_id", 'at', x."created_at")
      order by x."created_at", x."id")
    from "better_supabase"."invoice_dunning_history" x where x."invoice_id" = list_invoice_dunning_history.invoice
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."list_invoice_dunning_history"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_invoice_dunning_history"(uuid)
  to authenticated, service_role;

-- Hands open sales invoices over to a collection agency, a company or person
-- (agency_party_id). Their dunning stops, collection_status becomes
-- handed_over, and each invoice records invoice.collection_started and
-- a history row. At most 500 invoices; one that isn't an open sales invoice,
-- or was handed over already, refuses the whole call. Needs invoices.collect.
-- Returns the invoices.
create or replace function "better_supabase"."hand_over_to_collection" (
  invoice_ids     uuid[],
  agency_party_id text,
  note            text   default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_id uuid;
  v_result jsonb := '[]'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if nullif(trim(hand_over_to_collection.agency_party_id), '') is null or length(hand_over_to_collection.agency_party_id) > 150
    or coalesce(array_length(hand_over_to_collection.invoice_ids, 1), 0) not between 1 and 500
    or length(hand_over_to_collection.note) > 2000 then
    raise exception 'hand over 1 to 500 invoices to an agency party, with a note of at most 2000 characters' using errcode = '22023', hint = 'INVOICE_HAND_OVER_INVALID';
  end if;
  for v_id in select distinct x from unnest(hand_over_to_collection.invoice_ids) x order by x loop
    select * into v_row from "better_supabase"."invoices" x where x."id" = v_id and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", case when x."direction" = 'purchase' then 'invoices.purchase' else 'invoices.collect' end), false)) for update;
    if v_row."id" is null then
      raise exception 'no such invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
    if not v_row."kind" = 'invoice' or v_row."status" not in ('issued', 'partially_paid') or v_row."direction" <> 'sales' then
      raise exception 'only an open sales invoice goes to collection' using errcode = '55000', hint = 'INVOICE_NOT_PAYABLE';
    end if;
    if v_row."collection_status" is not null then
      raise exception 'the invoice was handed over to collection already' using errcode = 'PT409', hint = 'INVOICE_ALREADY_HANDED_OVER';
    end if;
    update "better_supabase"."invoices" x set
      "collection_status" = 'handed_over',
      "collection_agency_id" = trim(hand_over_to_collection.agency_party_id),
      "collection_handed_at" = now(),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    insert into "better_supabase"."invoice_dunning_history" ("tenant_id", "invoice_id", "kind", "level", "balance", "note")
    values (v_row."tenant_id", v_row."id", 'handed_over', v_row."dunning_level", (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total"), nullif(trim(hand_over_to_collection.note), ''));
    perform "better_supabase".emit_event('invoice.collection_started', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'agencyPartyId', trim(hand_over_to_collection.agency_party_id), 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'level', v_row."dunning_level"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.collection_started:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.collection_started',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice collection_started',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'agencyPartyId', trim(hand_over_to_collection.agency_party_id), 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text, 'level', v_row."dunning_level"),
    idempotency_key => 'invoice.collection_started:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    v_result := v_result || jsonb_build_array(to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb)));
  end loop;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."hand_over_to_collection"(uuid[], text, text)
  from public, anon;

grant execute
  on function "better_supabase"."hand_over_to_collection"(uuid[], text, text)
  to authenticated, service_role;

-- Sets the Peppol participant id of an organization ('organization' with the
-- organization id), a legal entity or a company. A null scheme and endpoint
-- remove it. Needs invoices.manage.
create or replace function "better_supabase"."set_invoice_e_endpoint" (
  tenant      uuid,
  party_kind  text,
  party_id    text,
  scheme      text default null,
  endpoint_id text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."e_invoice_endpoints";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', set_invoice_e_endpoint.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to manage invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if set_invoice_e_endpoint.party_kind not in ('organization', 'legal_entity', 'company')
    or nullif(trim(set_invoice_e_endpoint.party_id), '') is null
    or length(set_invoice_e_endpoint.party_id) > 150 then
    raise exception 'party_kind is organization, legal_entity or company, and party_id is a non-empty text of at most 150 characters' using errcode = '22023', hint = 'E_INVOICE_ENDPOINT_INVALID';
  end if;
  if set_invoice_e_endpoint.scheme is null and set_invoice_e_endpoint.endpoint_id is null then
    delete from "better_supabase"."e_invoice_endpoints" x
    where x."tenant_id" = set_invoice_e_endpoint.tenant
      and x."party_kind" = set_invoice_e_endpoint.party_kind
      and x."party_id" = set_invoice_e_endpoint.party_id;
    return null;
  end if;
  if set_invoice_e_endpoint.scheme !~ '^[0-9]{4}$'
    or nullif(trim(set_invoice_e_endpoint.endpoint_id), '') is null
    or length(set_invoice_e_endpoint.endpoint_id) > 200 then
    raise exception 'an endpoint is a four-digit EAS scheme and a non-empty id of at most 200 characters' using errcode = '22023', hint = 'E_INVOICE_ENDPOINT_INVALID';
  end if;
  insert into "better_supabase"."e_invoice_endpoints" ("tenant_id", "party_kind", "party_id", "scheme", "endpoint_id")
  values (set_invoice_e_endpoint.tenant, set_invoice_e_endpoint.party_kind, set_invoice_e_endpoint.party_id, set_invoice_e_endpoint.scheme, trim(set_invoice_e_endpoint.endpoint_id))
  on conflict ("tenant_id", "party_kind", "party_id") do update
    set "scheme" = excluded."scheme", "endpoint_id" = excluded."endpoint_id", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('scheme', v_row."scheme", 'id', v_row."endpoint_id");
end;
$$;

revoke execute
  on function "better_supabase"."set_invoice_e_endpoint"(uuid, text, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."set_invoice_e_endpoint"(uuid, text, text, text, text)
  to authenticated, service_role;

-- The Peppol participant ids of an invoice: the seller (its legal entity, else
-- the organization) and the buyer (its company). Each is null when none is set.
create or replace function "better_supabase"."e_invoice_endpoints" (
  invoice uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_seller jsonb;
  v_buyer jsonb;
begin
  select * into v_row from "better_supabase"."invoices" x where x."id" = e_invoice_endpoints.invoice and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false));
  if v_row."id" is null then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select coalesce(
    (select jsonb_build_object('scheme', e."scheme", 'id', e."endpoint_id") from "better_supabase"."e_invoice_endpoints" e where e."tenant_id" = v_row."tenant_id" and e."party_kind" = 'legal_entity' and e."party_id" = v_row.legal_entity_id::text),
    (select jsonb_build_object('scheme', e."scheme", 'id', e."endpoint_id") from "better_supabase"."e_invoice_endpoints" e where e."tenant_id" = v_row."tenant_id" and e."party_kind" = 'organization' and e."party_id" = v_row."tenant_id"::text)
  ) into v_seller;
  select jsonb_build_object('scheme', e."scheme", 'id', e."endpoint_id") into v_buyer from "better_supabase"."e_invoice_endpoints" e
  where e."tenant_id" = v_row."tenant_id" and e."party_kind" = 'company' and e."party_id" = v_row."company_id"::text;
  return jsonb_build_object('seller', v_seller, 'buyer', v_buyer);
end;
$$;

revoke execute on function "better_supabase"."e_invoice_endpoints"(uuid) from public, anon;

grant execute
  on function "better_supabase"."e_invoice_endpoints"(uuid)
  to authenticated, service_role;

-- The party that has a participant id: { organizationId, partyKind, partyId },
-- or null. A received document's supplier is found by it. A null tenant
-- searches every organization and needs the service role: a webhook finds the
-- organization a document was sent to by its receiver's participant id.
create or replace function "better_supabase"."find_e_endpoint_party" (
  tenant      uuid,
  scheme      text,
  endpoint_id text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or (find_e_endpoint_party.tenant is not null and coalesce(better_supabase.can('tenant', find_e_endpoint_party.tenant, 'invoices.read'), false))) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('organizationId', e."tenant_id", 'partyKind', e."party_kind", 'partyId', e."party_id")
    from "better_supabase"."e_invoice_endpoints" e
    where (find_e_endpoint_party.tenant is null or e."tenant_id" = find_e_endpoint_party.tenant)
      and e."scheme" = find_e_endpoint_party.scheme
      and lower(e."endpoint_id") = lower(find_e_endpoint_party.endpoint_id)
    order by case e."party_kind" when 'company' then 0 else 1 end, e."created_at"
    limit 1
  );
end;
$$;

revoke execute
  on function "better_supabase"."find_e_endpoint_party"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."find_e_endpoint_party"(uuid, text, text)
  to authenticated, service_role;

-- Records a document a channel took from the app (outbound, queued by
-- default; ready without a message id before the hand-over) or delivered to it
-- (inbound, received with an invoice, else unmatched). A repeat of the same
-- channel and message id changes nothing and returns created = false. Needs
-- invoices.send. Returns { created, delivery }.
create or replace function "better_supabase"."record_e_invoice_delivery" (
  tenant        uuid,
  direction     text,
  channel       text,
  message_id    text default null,
  format        text default null,
  state         text default null,
  invoice       uuid default null,
  reason        text default null,
  document_hash text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."invoices";
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_state text;
  v_created boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', record_e_invoice_delivery.tenant, 'invoices.send'), false)) then
    raise exception 'not allowed to send invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if record_e_invoice_delivery.direction not in ('outbound', 'inbound') then
    raise exception 'direction is outbound or inbound' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_state := coalesce(record_e_invoice_delivery.state, case
    when record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.message_id is null then 'ready'
    when record_e_invoice_delivery.direction = 'outbound' then 'queued'
    when record_e_invoice_delivery.invoice is null then 'unmatched'
    else 'received' end);
  if v_state not in ('ready', 'queued', 'pending', 'delivered', 'approved', 'rejected', 'received', 'unmatched')
    or (record_e_invoice_delivery.direction = 'outbound' and v_state in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'inbound' and v_state not in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.invoice is null)
    or nullif(trim(record_e_invoice_delivery.channel), '') is null
    or (nullif(trim(record_e_invoice_delivery.message_id), '') is null and v_state <> 'ready') then
    raise exception 'a delivery needs a channel, a message id unless it is ready, and a state that fits its direction (an outbound one an invoice)' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if record_e_invoice_delivery.invoice is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = record_e_invoice_delivery.invoice and x."tenant_id" = record_e_invoice_delivery.tenant;
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  insert into "better_supabase"."e_invoice_deliveries" ("tenant_id", "invoice_id", "direction", "format", "channel", "message_id", "state", "reason", "document_hash", "retention_required")
  values (record_e_invoice_delivery.tenant, record_e_invoice_delivery.invoice, record_e_invoice_delivery.direction, nullif(trim(record_e_invoice_delivery.format), ''), record_e_invoice_delivery.channel, nullif(trim(record_e_invoice_delivery.message_id), ''), v_state, nullif(trim(record_e_invoice_delivery.reason), ''), record_e_invoice_delivery.document_hash, nullif(trim(record_e_invoice_delivery.message_id), '') is not null)
  on conflict ("tenant_id", "channel", "message_id") do nothing
  returning * into v_delivery;
  if v_delivery."id" is null then
    v_created := false;
    select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
    where x."tenant_id" = record_e_invoice_delivery.tenant and x."channel" = record_e_invoice_delivery.channel and x."message_id" = record_e_invoice_delivery.message_id;
  elsif v_row."id" is not null then
    if v_state = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_received:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_received:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_state <> 'ready' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_sent:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_sent:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    end if;
  end if;
  return jsonb_build_object('created', v_created, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$$;

revoke execute
  on function
    "better_supabase"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text,
    text)
  from public, anon;

grant execute
  on function
    "better_supabase"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text,
    text)
  to authenticated, service_role;

-- Moves a delivery on along E_INVOICE_DELIVERY_TRANSITIONS: ready to queued
-- (with the message id the channel gave it) or rejected; queued to pending,
-- delivered or rejected; pending to delivered or rejected; delivered or
-- received to approved or rejected by an invoice response; unmatched to
-- received (with the invoice it became) or unmatched again with a new reason.
-- Needs invoices.send; only a person approves or rejects a received one.
-- Returns the delivery.

create or replace function "better_supabase"."set_e_invoice_delivery_state" (
  delivery   uuid,
  state      text,
  reason     text default null,
  invoice    uuid default null,
  message_id text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_target uuid;
  v_from text;
  v_to text := set_e_invoice_delivery_state.state;
  v_message text := nullif(trim(set_e_invoice_delivery_state.message_id), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = set_e_invoice_delivery_state.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  if v_delivery."direction" = 'inbound' and v_to in ('approved', 'rejected') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
    if v_delivery."pending_response_code" in ('CA', 'RE', 'AP', 'PD')
      and (v_delivery."pending_response_code" = 'RE') <> (v_to = 'rejected') then
      raise exception 'another answer is being sent to the seller, or may have reached them; send it again first' using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
    end if;
  end if;
  v_from := v_delivery."state";
  if not (
    (v_from = 'ready' and v_to in ('queued', 'rejected'))
    or (v_from = 'queued' and v_to in ('pending', 'delivered', 'rejected'))
    or (v_from = 'pending' and v_to in ('delivered', 'rejected'))
    or (v_from = 'delivered' and v_to in ('approved', 'rejected'))
    or (v_from = 'received' and v_to in ('approved', 'rejected'))
    or (v_from = 'unmatched' and v_to in ('received', 'unmatched'))
  ) then
    raise exception 'the delivery can''t move from its state to that one; see the e-invoicing delivery states' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_message is not null and v_delivery."message_id" is not null and v_message <> v_delivery."message_id" then
    raise exception 'the delivery already has another message id' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_message := coalesce(v_delivery."message_id", v_message);
  if v_message is null and v_to <> 'rejected' then
    raise exception 'a ready delivery is queued with the message id the channel gave it' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_target := coalesce(set_e_invoice_delivery_state.invoice, v_delivery."invoice_id");
  if v_to = 'received' and v_target is null then
    raise exception 'a received delivery names the invoice it became' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if v_target is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_target and x."tenant_id" = v_delivery."tenant_id";
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "reason" = nullif(trim(set_e_invoice_delivery_state.reason), ''),
    "invoice_id" = v_target,
    "message_id" = v_message,
    "retention_required" = x."retention_required" or v_message is not null,
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  if v_row."id" is not null then
    if v_to = 'queued' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_sent:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_sent:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_delivered:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_delivered:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_rejected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_rejected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_to = 'approved' then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_approved:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_approved:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_to = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_received:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_received:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    end if;
  end if;
  return jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text)
  to authenticated, service_role;

-- Records an invoice response on a delivery: the buyer's on a sent document,
-- ours on a received one. CA, AP and PD approve it, RE rejects it, and AB, IP
-- and UQ leave it open (a sent one is then delivered). A repeated or older
-- code, and one that contradicts an approval or a rejection, changes nothing.
-- It ends the reservation of reserve_e_invoice_response. Needs invoices.send.
-- Returns { changed, delivery }.
create or replace function "better_supabase"."record_e_invoice_response" (
  delivery      uuid,
  response_code text,
  reason        text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_from text;
  v_code text := upper(trim(record_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_code is null or v_code not in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD') then
    raise exception 'a response code is AB, IP, UQ, CA, RE, AP or PD' using errcode = '22023', hint = 'E_INVOICE_RESPONSE_INVALID';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = record_e_invoice_response.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if v_from in ('ready', 'unmatched') then
    raise exception 'only a document that was sent or received has a response' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_delivery."direction" = 'inbound' and v_code in ('CA', 'RE', 'AP', 'PD') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  v_changes := not coalesce(v_code = v_delivery."response_code", false)
    and (case v_code when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end) >= (case v_delivery."response_code" when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end)
    and not (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from));
  if v_delivery."pending_response_at" > now() - interval '5 minutes' and v_delivery."pending_response_code" <> v_code then
    raise exception 'the answer % is being sent to the seller', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  if not v_changes then
    update "better_supabase"."e_invoice_deliveries" x set "pending_response_code" = null, "pending_response_id" = null, "pending_response_at" = null
    where x."id" = v_delivery."id" and x."pending_response_code" = v_code;
    return jsonb_build_object('changed', false, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "response_code" = v_code,
    "pending_response_code" = null, "pending_response_id" = null, "pending_response_at" = null,
    "reason" = left(nullif(trim(record_e_invoice_response.reason), ''), 2000),
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  select * into v_row from "better_supabase"."invoices" x
  where x."id" = v_delivery."invoice_id" and x."tenant_id" = v_delivery."tenant_id";
  if v_row."id" is not null then
    perform "better_supabase".emit_event('invoice.e_invoice_responded', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_responded:' || v_delivery."id"::text || ':' || v_code, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_responded',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_responded',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction"),
    idempotency_key => 'invoice.e_invoice_responded:' || v_delivery."id"::text || ':' || v_code
  );
    if v_from is distinct from v_to and v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_delivered:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_delivered:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_from is distinct from v_to and v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_rejected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_rejected:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    elsif v_from is distinct from v_to then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.e_invoice_approved:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"),
    idempotency_key => 'invoice.e_invoice_approved:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    end if;
  end if;
  return jsonb_build_object('changed', true, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$$;

revoke execute
  on function "better_supabase"."record_e_invoice_response"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."record_e_invoice_response"(uuid, text, text)
  to authenticated, service_role;

-- Reserves the answer to a received document before it is sent, with every
-- check record_e_invoice_response makes, so a caller it would refuse sends
-- nothing. While one answer is being sent, every other is refused
-- (E_INVOICE_RESPONSE_PENDING). After a failed or lost send the seller may have
-- it, so the same code is reserved again with the same id, and another one only
-- with replace_unsent. Needs invoices.send. Returns { reserved, responseId,
-- delivery }; reserved is false when the answer would change nothing.
create or replace function "better_supabase"."reserve_e_invoice_response" (
  delivery       uuid,
  response_code  text,
  replace_unsent boolean default false
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_from text;
  v_code text := upper(trim(reserve_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_code is null or v_code not in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD') then
    raise exception 'a response code is AB, IP, UQ, CA, RE, AP or PD' using errcode = '22023', hint = 'E_INVOICE_RESPONSE_INVALID';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = reserve_e_invoice_response.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if v_from in ('ready', 'unmatched') then
    raise exception 'only a document that was sent or received has a response' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_delivery."direction" = 'inbound' and v_code in ('CA', 'RE', 'AP', 'PD') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  v_changes := not coalesce(v_code = v_delivery."response_code", false)
    and (case v_code when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end) >= (case v_delivery."response_code" when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end)
    and not (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from));
  if v_delivery."direction" <> 'inbound' then
    raise exception 'only a received document is answered' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if not v_changes then
    return jsonb_build_object('reserved', false, 'responseId', null, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
  end if;
  if v_delivery."pending_response_at" > now() - interval '5 minutes' then
    raise exception 'the answer % is being sent to the seller', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  if v_delivery."pending_response_code" <> v_code and not coalesce(reserve_e_invoice_response.replace_unsent, false) then
    raise exception 'the answer % failed to send but may have reached the seller; send it again, or replace it when you know it did not', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "pending_response_id" = case when x."pending_response_code" = v_code then x."pending_response_id" else gen_random_uuid() end,
    "pending_response_code" = v_code,
    "pending_response_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  return jsonb_build_object('reserved', true, 'responseId', v_delivery."pending_response_id", 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$$;

revoke execute
  on function "better_supabase"."reserve_e_invoice_response"(uuid, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."reserve_e_invoice_response"(uuid, text, boolean)
  to authenticated, service_role;

-- Says the sending of a reserved answer failed, so it can be tried again at
-- once. Needs invoices.send.
create or replace function "better_supabase"."release_e_invoice_response" (
  delivery    uuid,
  response_id uuid
)
  returns void
  language sql
  security definer
  set search_path = ''
  as $$
  select better_supabase.raise_actor_readonly() where not (better_supabase.actor_may_write());

  update "better_supabase"."e_invoice_deliveries" x set "pending_response_at" = null
  where x."id" = release_e_invoice_response.delivery
    and x."pending_response_id" = release_e_invoice_response.response_id
    and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false));
$$;

revoke execute
  on function "better_supabase"."release_e_invoice_response"(uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."release_e_invoice_response"(uuid, uuid)
  to authenticated, service_role;

-- Accepts a purchase bill that arrived over the network: issues the draft and
-- moves its document to approved, both or neither. Needs what issue_invoice and
-- set_e_invoice_delivery_state need. Returns { invoice, delivery }.
-- @bsb-human-only
create or replace function "better_supabase"."accept_e_invoice" (
  delivery  uuid,
  issued_on date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_invoice jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = accept_e_invoice.delivery and x."direction" = 'inbound' and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."invoice_id" is null then
    raise exception 'no such received bill you can accept' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_invoice := "better_supabase"."issue_invoice"(v_delivery."invoice_id", accept_e_invoice.issued_on);
  return jsonb_build_object('invoice', v_invoice, 'delivery', "better_supabase"."set_e_invoice_delivery_state"(v_delivery."id", 'approved'));
end;
$$;

revoke execute on function "better_supabase"."accept_e_invoice"(uuid, date) from public, anon;

grant execute
  on function "better_supabase"."accept_e_invoice"(uuid, date)
  to authenticated, service_role;

-- The delivery a channel knows by a message id, or null. A null tenant searches
-- every organization and needs the service role: a status webhook names the
-- message, not the organization.
create or replace function "better_supabase"."find_e_invoice_delivery" (
  channel    text,
  message_id text,
  tenant     uuid default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or (find_e_invoice_delivery.tenant is not null and coalesce(better_supabase.can('tenant', find_e_invoice_delivery.tenant, 'invoices.read'), false))) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'responseCode', x."response_code", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    from "better_supabase"."e_invoice_deliveries" x
    where x."channel" = find_e_invoice_delivery.channel
      and x."message_id" = find_e_invoice_delivery.message_id
      and (find_e_invoice_delivery.tenant is null or x."tenant_id" = find_e_invoice_delivery.tenant)
    order by x."created_at"
    limit 1
  );
end;
$$;

revoke execute
  on function "better_supabase"."find_e_invoice_delivery"(text, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."find_e_invoice_delivery"(text, text, uuid)
  to authenticated, service_role;

-- Records where a party with a participant id stands at its access point's SMP:
-- not_registered, sender, smp_registration, receiver or rejected. Needs
-- invoices.manage and an endpoint set with set_invoice_e_endpoint. Returns the
-- registration.
create or replace function "better_supabase"."set_e_invoice_registration" (
  tenant       uuid,
  party_kind   text,
  party_id     text,
  channel      text,
  registration text,
  reason       text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."e_invoice_endpoints";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', set_e_invoice_registration.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to manage invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if set_e_invoice_registration.registration is null
    or set_e_invoice_registration.registration not in ('not_registered', 'sender', 'smp_registration', 'receiver', 'rejected')
    or nullif(trim(set_e_invoice_registration.channel), '') is null
    or length(set_e_invoice_registration.channel) > 100 then
    raise exception 'a registration names its channel and is not_registered, sender, smp_registration, receiver or rejected' using errcode = '22023', hint = 'E_INVOICE_REGISTRATION_INVALID';
  end if;
  update "better_supabase"."e_invoice_endpoints" x set
    "registration" = set_e_invoice_registration.registration,
    "registration_channel" = set_e_invoice_registration.channel,
    "registration_reason" = left(nullif(trim(set_e_invoice_registration.reason), ''), 2000),
    "updated_at" = now()
  where x."tenant_id" = set_e_invoice_registration.tenant
    and x."party_kind" = set_e_invoice_registration.party_kind
    and x."party_id" = set_e_invoice_registration.party_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'set the party''s participant id with set_invoice_e_endpoint first' using errcode = 'P0002', hint = 'E_INVOICE_ENDPOINT_MISSING';
  end if;
  return jsonb_build_object('partyKind', v_row."party_kind", 'partyId', v_row."party_id", 'scheme', v_row."scheme", 'id', v_row."endpoint_id", 'registration', coalesce(v_row."registration", 'not_registered'), 'channel', v_row."registration_channel", 'reason', v_row."registration_reason", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."set_e_invoice_registration"(uuid, text, text, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."set_e_invoice_registration"(uuid, text, text, text, text, text)
  to authenticated, service_role;

-- The participant ids of an organization's own parties (the organization and
-- its legal entities) with where each stands at its SMP.
create or replace function "better_supabase"."list_e_invoice_registrations" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_e_invoice_registrations.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('partyKind', x."party_kind", 'partyId', x."party_id", 'scheme', x."scheme", 'id', x."endpoint_id", 'registration', coalesce(x."registration", 'not_registered'), 'channel', x."registration_channel", 'reason', x."registration_reason", 'updatedAt', x."updated_at") order by x."party_kind" desc, x."party_id")
    from "better_supabase"."e_invoice_endpoints" x
    where x."tenant_id" = list_e_invoice_registrations.tenant
      and x."party_kind" in ('organization', 'legal_entity')
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."list_e_invoice_registrations"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_e_invoice_registrations"(uuid)
  to authenticated, service_role;

-- The deliveries of an organization, newest first, at most 500, filtered by
-- direction, state or invoice.
create or replace function "better_supabase"."list_e_invoice_deliveries" (
  tenant    uuid,
  direction text default null,
  state     text default null,
  invoice   uuid default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_e_invoice_deliveries.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'responseCode', x."response_code", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc)
    from (
      select * from "better_supabase"."e_invoice_deliveries" y
      where y."tenant_id" = list_e_invoice_deliveries.tenant
        and (list_e_invoice_deliveries.direction is null or y."direction" = list_e_invoice_deliveries.direction)
        and (list_e_invoice_deliveries.state is null or y."state" = list_e_invoice_deliveries.state)
        and (list_e_invoice_deliveries.invoice is null or y."invoice_id" = list_e_invoice_deliveries.invoice)
      order by y."created_at" desc
      limit 500
    ) x
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."list_e_invoice_deliveries"(uuid, text, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_e_invoice_deliveries"(uuid, text, text, uuid)
  to authenticated, service_role;

create table "better_supabase"."invoice_open_items" (
  "tenant_id"     uuid   not null,
  "party_id"      text,
  "side"          text   not null constraint bsb_invoice_open_items_side_check
    check ("side" in ('customer', 'supplier')),
  "document_type" text   not null default 'invoice'
    constraint bsb_invoice_open_items_document_type_check
    check ("document_type" in ('invoice', 'unallocated_payment')),
  "document_id"   uuid   not null,
  "currency"      text   not null constraint "bsb_invoices_open_items_currency"
    check ("currency" ~ '^[A-Z]{3}$'),
  "due_on"        date,
  "issued_on"     date,
  "gross"         bigint not null,
  "balance"       bigint not null,
  primary key ("tenant_id", "document_type", "document_id")
);

create index invoice_open_items_document_idx
  on "better_supabase"."invoice_open_items" ("document_id");

create index invoice_open_items_party_idx
  on "better_supabase"."invoice_open_items" ("tenant_id", "party_id", "side");

create index invoice_open_items_due_idx
  on "better_supabase"."invoice_open_items" ("tenant_id", "due_on");

alter table "better_supabase"."invoice_open_items"
  enable row level security;

revoke all on "better_supabase"."invoice_open_items" from public, anon, authenticated;

grant select on "better_supabase"."invoice_open_items" to authenticated;

grant all on "better_supabase"."invoice_open_items" to service_role;

create policy bsb_invoice_open_items_read on "better_supabase"."invoice_open_items"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))));

-- Writes the stored row of one invoice again from the invoice as it stands.
create or replace function "better_supabase"."refresh_open_item_of" (
  invoice uuid
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  delete from "better_supabase"."invoice_open_items" e
  where e."document_id" = refresh_open_item_of.invoice and e."document_type" = 'invoice';
  insert into "better_supabase"."invoice_open_items" ("tenant_id", "party_id", "side", "document_type", "document_id", "currency", "due_on", "issued_on", "gross", "balance")
  select x."tenant_id", coalesce(x."company_id"::text, x."contact_id"::text), case when x."direction" = 'purchase' then 'supplier' else 'customer' end, 'invoice', x."id", x."currency"::text,
    x."due_on", x."issued_on", (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total")::bigint, (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::bigint
  from "better_supabase"."invoices" x
  where x."id" = refresh_open_item_of.invoice
    and x."kind" = 'invoice'
    and x."status" in ('issued', 'partially_paid', 'paid')
    and x."issued_on" is not null
    and (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <> 0;
end;
$$;

revoke execute
  on function "better_supabase"."refresh_open_item_of"(uuid)
  from public, anon, authenticated;

create or replace function "better_supabase"."refresh_open_item"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'DELETE' then
    delete from "better_supabase"."invoice_open_items" e
    where e."document_id" = old."id" and e."document_type" = 'invoice';
    return null;
  end if;
  perform "better_supabase"."refresh_open_item_of"(new."id");
  return null;
end;
$$;

revoke execute on function "better_supabase"."refresh_open_item"() from public, anon, authenticated;

create trigger "bsb_invoice_open_items_refresh"
  after insert or delete or update of "status",
    "paid_total",
    "total",
    "credited_total",
    "due_on", "issued_on", "kind", "currency", "company_id", "contact_id", "direction"
on "better_supabase"."invoices"
  for each row
  execute function "better_supabase"."refresh_open_item"();

create or replace function "better_supabase"."refresh_open_item_charge"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op in ('UPDATE', 'DELETE') then
    perform "better_supabase"."refresh_open_item_of"(old."invoice_id");
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    perform "better_supabase"."refresh_open_item_of"(new."invoice_id");
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."refresh_open_item_charge"()
  from public, anon, authenticated;

create trigger "bsb_invoice_open_items_charge"
  after insert or update or delete on "better_supabase"."invoice_charges"
  for each row
  execute function "better_supabase"."refresh_open_item_charge"();

-- Keeps the unallocated row of a party credit account next to its balance.
create or replace function "better_supabase"."refresh_open_credit"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if not exists (
    select 1 from "better_supabase"."ledger_accounts" a
    where a."id" = new."account_id"
      and a."managed_by" = 'invoices' and a."holder_type" = 'invoice_party'
  ) then
    return null;
  end if;
  delete from "better_supabase"."invoice_open_items" e
  where e."document_id" = new."account_id" and e."document_type" = 'unallocated_payment';
  insert into "better_supabase"."invoice_open_items" ("tenant_id", "party_id", "side", "document_type", "document_id", "currency", "due_on", "issued_on", "gross", "balance")
  select a."tenant_id", a."holder_id", 'customer', 'unallocated_payment', a."id", a."unit"::text,
    null::date, null::date, b."balance"::bigint, b."balance"::bigint
  from "better_supabase"."ledger_accounts" a
  join "better_supabase"."ledger_balances" b on b."account_id" = a."id"
  where a."id" = new."account_id"
    and a."managed_by" = 'invoices'
    and a."holder_type" = 'invoice_party'
    and b."balance" < 0;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."refresh_open_credit"()
  from public, anon, authenticated;

create trigger "bsb_invoice_open_items_credit"
  after insert or update of "balance" on "better_supabase"."ledger_balances"
  for each row
  execute function "better_supabase"."refresh_open_credit"();

-- Writes every stored row of one organization again. No permission check:
-- rebuild_open_items and the module's data migration call it.
create or replace function "better_supabase"."rebuild_open_items_of" (
  tenant uuid
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  delete from "better_supabase"."invoice_open_items" e where e."tenant_id" = rebuild_open_items_of.tenant;
  insert into "better_supabase"."invoice_open_items" ("tenant_id", "party_id", "side", "document_type", "document_id", "currency", "due_on", "issued_on", "gross", "balance")
  select x."tenant_id", coalesce(x."company_id"::text, x."contact_id"::text), case when x."direction" = 'purchase' then 'supplier' else 'customer' end, 'invoice', x."id", x."currency"::text,
    x."due_on", x."issued_on", (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total")::bigint, (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::bigint
  from "better_supabase"."invoices" x
  where x."tenant_id" = rebuild_open_items_of.tenant
    and x."kind" = 'invoice'
    and x."status" in ('issued', 'partially_paid', 'paid')
    and x."issued_on" is not null
    and (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <> 0
  union all
  select a."tenant_id", a."holder_id", 'customer', 'unallocated_payment', a."id", a."unit"::text,
    null::date, null::date, b."balance"::bigint, b."balance"::bigint
  from "better_supabase"."ledger_accounts" a
  join "better_supabase"."ledger_balances" b on b."account_id" = a."id"
  where a."tenant_id" = rebuild_open_items_of.tenant
    and a."managed_by" = 'invoices'
    and a."holder_type" = 'invoice_party'
    and b."balance" < 0;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."rebuild_open_items_of"(uuid)
  from public, anon, authenticated;

-- Rebuilds the open items of one organization. An import calls it once after
-- the documents are in, and doctor names it as the fix for drift.
create or replace function "better_supabase"."rebuild_open_items" (
  tenant uuid
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', rebuild_open_items.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return "better_supabase"."rebuild_open_items_of"(rebuild_open_items.tenant);
end;
$$;

revoke execute
  on function "better_supabase"."rebuild_open_items"(uuid)
  from public, anon, authenticated;

grant execute on function "better_supabase"."rebuild_open_items"(uuid) to service_role;

-- The stored rows that differ from the fold, at most 100. No permission
-- check: open_items_drift and import_integrity call it.
create or replace function "better_supabase"."open_items_drift_rows" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := open_items_drift_rows.tenant;
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'documentType', coalesce(s.document_type, f.document_type), 'documentId', coalesce(s.document, f.document),
        'stored', s.balance::text, 'fold', f.balance::text)
      order by coalesce(s.document_type, f.document_type), coalesce(s.document, f.document))
    from (
      select e."document_type" as document_type, e."document_id" as document, e."party_id" as party,
        e."gross" as gross, e."balance" as balance
      from "better_supabase"."invoice_open_items" e where e."tenant_id" = v_tenant
    ) s
    full join (select 'invoice'::text as document_type, x."id" as document, coalesce(x."company_id"::text, x."contact_id"::text) as party,
      (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total")::bigint as gross, (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::bigint as balance
    from "better_supabase"."invoices" x
    where x."tenant_id" = v_tenant
      and x."kind" = 'invoice'
      and x."status" in ('issued', 'partially_paid', 'paid')
      and x."issued_on" is not null
      and (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <> 0
    union all
    select 'unallocated_payment'::text, a."id", a."holder_id", c.amount, c.amount
    from "better_supabase"."ledger_accounts" a
    cross join lateral (
      select coalesce(sum(e."amount"), 0)::bigint as amount from "better_supabase"."ledger_entries" e
      join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
      where e."account_id" = a."id" and (y."effective_at" at time zone 'UTC')::date <= current_date
    ) c
    where a."tenant_id" = v_tenant and a."managed_by" = 'invoices'
      and a."holder_type" = 'invoice_party' and c.amount < 0) f
      on f.document_type = s.document_type and f.document = s.document
    where s.document is null or f.document is null
      or s.balance <> f.balance or s.gross <> f.gross or s.party is distinct from f.party
    limit 100
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."open_items_drift_rows"(uuid)
  from public, anon, authenticated;

-- Where the stored open items of one organization differ from the fold over
-- invoices and ledger entries. An empty array means none.
create or replace function "better_supabase"."open_items_drift" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_items_drift.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return "better_supabase"."open_items_drift_rows"(open_items_drift.tenant);
end;
$$;

revoke execute on function "better_supabase"."open_items_drift"(uuid) from public, anon;

grant execute on function "better_supabase"."open_items_drift"(uuid) to authenticated, service_role;

-- One page of today's open items, with a total that stops at count_cap, by due
-- date (none last), then document. after is the nextCursor of the previous
-- page, [dueOn, documentId, documentType], and the page continues strictly
-- after it (keyset, no offset).

create or replace function "better_supabase"."open_items_page" (
  tenant    uuid,
  side      text    default null,
  party_id  text    default null,
  "limit"   integer default 50,
  after     jsonb   default null,
  count_cap integer default 10000
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_total integer;
  v_rows jsonb;
  v_limit integer := least(greatest(coalesce(open_items_page."limit", 50), 1), 200);
  v_after jsonb := open_items_page.after;
  v_due date;
  v_doc uuid;
  v_type text;
  v_more boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_items_page.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if v_after is not null and jsonb_typeof(v_after) <> 'null' then
    if jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3
      or not (jsonb_typeof(v_after -> 0) = 'null' or coalesce(v_after ->> 0, '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
      or coalesce(v_after ->> 1, '') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      or jsonb_typeof(v_after -> 2) is distinct from 'string' then
      raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVOICE_OPEN_ITEMS_INVALID';
    end if;
    v_due := (v_after ->> 0)::date;
    v_doc := (v_after ->> 1)::uuid;
    v_type := v_after ->> 2;
  end if;
  select count(*) into v_total from "better_supabase"."invoice_open_items" e
  where e."tenant_id" = open_items_page.tenant
    and e."balance" <> 0
    and (e."document_type" = 'unallocated_payment' or e."issued_on" <= current_date)
    and (open_items_page.party_id is null or e."party_id" = open_items_page.party_id)
    and (open_items_page.side is null or e."side" = open_items_page.side);
  select coalesce(jsonb_agg(to_jsonb(p) order by p."dueOn" nulls last, p."documentId", p."documentType"), '[]'::jsonb) into v_rows from (
    select e."side" as side, e."party_id" as "partyId", e."document_type" as "documentType",
      e."document_id" as "documentId", e."currency" as currency, e."due_on" as "dueOn",
      e."issued_on" as "issuedOn", e."gross"::text as amount, e."balance"::text as balance
    from "better_supabase"."invoice_open_items" e
    where e."tenant_id" = open_items_page.tenant
      and e."balance" <> 0
      and (e."document_type" = 'unallocated_payment' or e."issued_on" <= current_date)
      and (open_items_page.party_id is null or e."party_id" = open_items_page.party_id)
      and (open_items_page.side is null or e."side" = open_items_page.side)
      and (v_doc is null
        or (v_due is not null and (e."due_on" > v_due or e."due_on" is null
          or (e."due_on" = v_due and (e."document_id", e."document_type") > (v_doc, v_type))))
        or (v_due is null and e."due_on" is null and (e."document_id", e."document_type") > (v_doc, v_type)))
    order by e."due_on" nulls last, e."document_id", e."document_type"
    limit v_limit + 1
  ) p;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  return jsonb_build_object('rows', v_rows, 'total', least(v_total, coalesce(open_items_page.count_cap, 10000)),
    'nextCursor', case when v_more then jsonb_build_array(v_rows -> -1 -> 'dueOn', v_rows -> -1 -> 'documentId', v_rows -> -1 -> 'documentType') end);
end;
$$;

revoke execute
  on function "better_supabase"."open_items_page"(uuid, text, text, integer, jsonb, integer)
  from public, anon;

grant execute
  on function "better_supabase"."open_items_page"(uuid, text, text, integer, jsonb, integer)
  to authenticated, service_role;

-- Everything a party still owes or is owed on an invoice date: open invoices
-- and bills with their balance as of the day (payments dated later don't
-- count), and the party's unallocated payments as negative balances. Each item
-- has a bucket by days past due: current, days1To30, days31To60, days61To90,
-- over90 or unallocated. party_id and side (customer or supplier) narrow it.
-- Credit notes are counted as they stand today.
create or replace function "better_supabase"."open_items_for_party" (
  tenant   uuid,
  party_id text default null,
  as_of    date default null,
  side     text default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_as_of date := coalesce(open_items_for_party.as_of, current_date);
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', open_items_for_party.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if open_items_for_party.side is not null and open_items_for_party.side not in ('customer', 'supplier') then
    raise exception 'side is customer or supplier' using errcode = '22023', hint = 'INVOICE_OPEN_ITEMS_INVALID';
  end if;
  
  if v_as_of = current_date then
    return coalesce((
      select jsonb_agg(s.item order by s.ord_side, s.ord_party, s.ord_due nulls last, s.ord_document)
      from (
        select jsonb_build_object(
            'side', e."side", 'partyId', e."party_id", 'documentType', e."document_type", 'documentId', e."document_id",
            'currency', e."currency", 'issuedOn', e."issued_on", 'dueOn', e."due_on",
            'amount', e."gross"::text, 'balance', e."balance"::text,
            'daysOverdue', case when e."due_on" is null then 0 else v_as_of - e."due_on" end,
            'bucket', case when e."document_type" = 'unallocated_payment' then 'unallocated'
              when case when e."due_on" is null then 0 else v_as_of - e."due_on" end <= 0 then 'current'
              when case when e."due_on" is null then 0 else v_as_of - e."due_on" end <= 30 then 'days1To30' when case when e."due_on" is null then 0 else v_as_of - e."due_on" end <= 60 then 'days31To60'
              when case when e."due_on" is null then 0 else v_as_of - e."due_on" end <= 90 then 'days61To90' else 'over90' end)
            || coalesce(case when x."id" is null then null else jsonb_build_object('identifier', x."identifier"::text, 'discountDueOn', x."discount_due_on", 'discountAmount', coalesce(x."discount_amount_early", 0)::bigint::text, 'legalEntityId', x.legal_entity_id) end, '{}'::jsonb) as item,
          e."side" as ord_side, e."party_id" as ord_party, e."due_on" as ord_due, e."document_id" as ord_document
        from "better_supabase"."invoice_open_items" e
        left join "better_supabase"."invoices" x on e."document_type" = 'invoice' and x."id" = e."document_id"
        where e."tenant_id" = open_items_for_party.tenant
          and e."balance" <> 0
          and (e."document_type" = 'unallocated_payment' or e."issued_on" <= v_as_of)
          and (open_items_for_party.party_id is null or e."party_id" = open_items_for_party.party_id)
          and (open_items_for_party.side is null or e."side" = open_items_for_party.side)
      ) s
    ), '[]'::jsonb);
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'side', e.side, 'partyId', e.party, 'documentType', e.document_type, 'documentId', e.id,
        'identifier', e.identifier, 'currency', e.currency, 'issuedOn', e.issued_on, 'dueOn', e.due_on,
        'amount', e.gross::text, 'balance', e.balance::text, 'daysOverdue', e.days,
        'bucket', case when e.document_type = 'unallocated_payment' then 'unallocated'
          when e.days <= 0 then 'current' when e.days <= 30 then 'days1To30' when e.days <= 60 then 'days31To60'
          when e.days <= 90 then 'days61To90' else 'over90' end,
        'discountDueOn', e.discount_due_on, 'discountAmount', e.discount_amount::text,
        'legalEntityId', e.entity)
      order by e.side, e.party, e.due_on nulls last, e.id)
    from (
      select d.*, case when d.due_on is null then 0 else v_as_of - d.due_on end as days
      from (
        select 'invoice'::text as document_type, x."id" as id, case when x."direction" = 'purchase' then 'supplier' else 'customer' end as side, coalesce(x."company_id"::text, x."contact_id"::text) as party,
          x."identifier"::text as identifier, x."currency"::text as currency, x."issued_on" as issued_on, x."due_on" as due_on,
          (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total")::bigint as gross,
          case when open_items_for_party.as_of is null or open_items_for_party.as_of = current_date
            then (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::bigint
            else (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - (select coalesce(-sum(e."amount"), 0)::bigint from "better_supabase"."ledger_entries" e
      join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
      join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
      where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text
        and (y."effective_at" at time zone 'UTC')::date <= v_as_of))::bigint
          end as balance,
          x."discount_due_on" as discount_due_on,
          coalesce(x."discount_amount_early", 0)::bigint as discount_amount,
          x.legal_entity_id as entity
        from "better_supabase"."invoices" x
        where x."tenant_id" = open_items_for_party.tenant
          and x."kind" = 'invoice'
          and x."status" in ('issued', 'partially_paid', 'paid')
          and x."issued_on" <= v_as_of
          and (open_items_for_party.party_id is null or (x."company_id"::text = open_items_for_party.party_id or x."contact_id"::text = open_items_for_party.party_id))
        union all
        select 'unallocated_payment'::text, a."id", 'customer'::text, a."holder_id", null::text, a."unit"::text,
          null::date, null::date, (-c.amount)::bigint, (-c.amount)::bigint, null::date, 0::bigint, null::uuid
        from "better_supabase"."ledger_accounts" a
        cross join lateral (
          select coalesce(-sum(e."amount"), 0)::bigint as amount from "better_supabase"."ledger_entries" e
          join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
          where e."account_id" = a."id" and (y."effective_at" at time zone 'UTC')::date <= v_as_of
        ) c
        where a."tenant_id" = open_items_for_party.tenant and a."managed_by" = 'invoices'
          and a."holder_type" = 'invoice_party'
          and (open_items_for_party.party_id is null or a."holder_id" = open_items_for_party.party_id)
          and c.amount > 0
      ) d
      where d.balance <> 0
    ) e
    where open_items_for_party.side is null or e.side = open_items_for_party.side
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."open_items_for_party"(uuid, text, date, text)
  from public, anon;

grant execute
  on function "better_supabase"."open_items_for_party"(uuid, text, date, text)
  to authenticated, service_role;

-- The open items of an organization summed per party and currency in the ageing
-- buckets, with what is outstanding after unallocated payments.
create or replace function "better_supabase"."open_item_ageing" (
  tenant uuid,
  side   text default null,
  as_of  date default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object('side', k.side, 'partyId', k.party, 'currency', k.currency,
        'current', k.cur::text, 'days1To30', k.d30::text, 'days31To60', k.d60::text, 'days61To90', k.d90::text,
        'over90', k.over::text, 'unallocated', k.unal::text, 'outstanding', k.total::text)
      order by k.side, k.party, k.currency)
    from (
      select r.side, r."partyId" as party, r.currency,
        coalesce(sum(r.balance) filter (where r.bucket = 'current'), 0) as cur,
        coalesce(sum(r.balance) filter (where r.bucket = 'days1To30'), 0) as d30,
        coalesce(sum(r.balance) filter (where r.bucket = 'days31To60'), 0) as d60,
        coalesce(sum(r.balance) filter (where r.bucket = 'days61To90'), 0) as d90,
        coalesce(sum(r.balance) filter (where r.bucket = 'over90'), 0) as over,
        coalesce(sum(r.balance) filter (where r.bucket = 'unallocated'), 0) as unal,
        coalesce(sum(r.balance), 0) as total
      from jsonb_to_recordset("better_supabase"."open_items_for_party"(open_item_ageing.tenant, null, open_item_ageing.as_of, open_item_ageing.side))
        as r(side text, "partyId" text, currency text, balance bigint, bucket text)
      group by r.side, r."partyId", r.currency
    ) k
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_item_ageing"(uuid, text, date) from public, anon;

grant execute
  on function "better_supabase"."open_item_ageing"(uuid, text, date)
  to authenticated, service_role;

-- What allocate_payment covered, per payment reference.
create or replace function "better_supabase"."list_invoice_allocations" (
  tenant     uuid,
  reference  text default null,
  invoice_id uuid default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_invoice_allocations.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('currency', (select x."currency"::text from "better_supabase"."invoices" x where x."id" = b."invoice_id"), 'reference', b."reference", 'partyId', b."party_id", 'invoiceId', b."invoice_id",
        'source', b."source", 'amount', b."amount"::text, 'discount', b."discount"::text,
        'paymentId', b."payment_id", 'discountPaymentId', b."discount_payment_id",
        'allocatedOn', b."allocated_on", 'unallocatedAt', b."unallocated_at") order by b."created_at", b."id")
    from "better_supabase"."invoice_allocations" b
    where b."tenant_id" = list_invoice_allocations.tenant
      and (list_invoice_allocations.reference is null or b."reference" = list_invoice_allocations.reference)
      and (list_invoice_allocations.invoice_id is null or b."invoice_id" = list_invoice_allocations.invoice_id)
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."list_invoice_allocations"(uuid, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_invoice_allocations"(uuid, text, uuid)
  to authenticated, service_role;

-- Allocates one payment (or party credit) to several invoices or bills.
-- payment: { partyId, side (customer or supplier, default customer), amount,
-- currency, receivedOn, reference, method, note, source (payment or credit) };
-- allocations: [{ invoiceId, amount, takeDiscount (default true) }]. An
-- allocation under the balance is a partial payment. A customer's payment that
-- is more than its allocations leaves the rest as the party's credit; a
-- supplier payment is allocated in full. When the payment arrives by the
-- invoice's discount_due_on and leaves at most discount_amount_early open, the
-- rest is taken as an early payment discount, posted as its own ledger
-- transaction and booked in accounting. source credit draws on the party's
-- credit instead of receiving cash. The reference is required and unique per
-- organization; repeating a call returns what it allocated.
create or replace function "better_supabase"."allocate_payment" (
  tenant      uuid,
  payment     jsonb,
  allocations jsonb,
  actor       jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := allocate_payment.tenant;
  v_party text := nullif(trim(allocate_payment.payment ->> 'partyId'), '');
  v_side text := coalesce(allocate_payment.payment ->> 'side', 'customer');
  v_supplier boolean;
  v_use_credit boolean := coalesce(allocate_payment.payment ->> 'source', 'payment') = 'credit';
  v_currency text := upper(allocate_payment.payment ->> 'currency');
  v_reference text := nullif(trim(allocate_payment.payment ->> 'reference'), '');
  v_received date;
  v_amount bigint;
  v_allocations jsonb := coalesce(allocate_payment.allocations, '[]'::jsonb);
  v_sum bigint := 0;
  v_remainder bigint := 0;
  v_alloc record;
  v_row "better_supabase"."invoices";
  v_balance bigint;
  v_early bigint;
  v_due date;
  v_discount bigint;
  v_ref text;
  v_pay uuid;
  v_disc uuid;
  v_account uuid;
  v_credit uuid;
  v_was text;
  v_method text := coalesce(nullif(trim(allocate_payment.payment ->> 'method'), ''), 'allocation');
  v_note text := nullif(trim(allocate_payment.payment ->> 'note'), '');
  v_credited bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', allocate_payment.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to record payments in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if jsonb_typeof(allocate_payment.payment) is distinct from 'object' then
    raise exception 'payment is an object of partyId, amount, currency and reference' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  if v_party is null or length(v_party) > 150 then
    raise exception 'a party id is a non-empty text of at most 150 characters' using errcode = '22023', hint = 'INVOICE_PARTY_INVALID';
  end if;
  if v_side not in ('customer', 'supplier') then
    raise exception 'side is customer or supplier' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  v_supplier := v_side = 'supplier';
  if v_supplier and v_use_credit then
    raise exception 'only a customer''s credit is drawn on' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is a three-letter ISO 4217 code' using errcode = '22023', hint = 'INVOICE_CURRENCY_INVALID';
  end if;
  if v_reference is null then
    raise exception 'a payment needs a reference, such as the bank transaction id' using errcode = '22023', hint = 'INVOICE_PAYMENT_REFERENCE_REQUIRED';
  end if;
  begin
    v_received := coalesce(nullif(allocate_payment.payment ->> 'receivedOn', '')::date, current_date);
  exception when others then
    raise exception 'receivedOn is a date' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end;
  if not v_use_credit then
    if coalesce(allocate_payment.payment ->> 'amount', '') !~ '^[0-9]{1,18}$' or (allocate_payment.payment ->> 'amount')::bigint = 0 then
      raise exception 'a payment has a positive amount' using errcode = '22023', hint = 'INVOICE_PAYMENT_INVALID';
    end if;
    v_amount := (allocate_payment.payment ->> 'amount')::bigint;
  end if;
  if jsonb_typeof(v_allocations) <> 'array' or jsonb_array_length(v_allocations) = 0 or exists (
    select 1 from jsonb_array_elements(v_allocations) x
    where jsonb_typeof(x.value) <> 'object'
      or coalesce(x.value ->> 'invoiceId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(x.value ->> 'amount', '') !~ '^[0-9]{1,18}$'
      or (x.value ->> 'amount')::bigint = 0
      or (x.value ? 'takeDiscount' and jsonb_typeof(x.value -> 'takeDiscount') <> 'boolean')
  ) or (
    select count(*) <> count(distinct x.value ->> 'invoiceId') from jsonb_array_elements(v_allocations) x
  ) then
    raise exception 'allocations is a non-empty array of { invoiceId, amount, takeDiscount? } with a positive amount, one per invoice' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference) then
    if exists (select 1 from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference and b."unallocated_at" is not null) then
      raise exception 'this payment reference was allocated and unallocated; allocate the payment again under a new reference' using errcode = '55000', hint = 'INVOICE_ALLOCATION_REFERENCE_USED';
    end if;
    return jsonb_build_object(
      'reference', v_reference,
      'currency', (select min(x."currency"::text) from "better_supabase"."invoices" x join "better_supabase"."invoice_allocations" b on b."invoice_id" = x."id" where b."tenant_id" = v_tenant and b."reference" = v_reference),
      'partyId', (select min(b."party_id") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference),
      'allocated', coalesce((select sum(b."amount") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference and b."unallocated_at" is null), 0)::text,
      'discount', coalesce((select sum(b."discount") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference and b."unallocated_at" is null), 0)::text,
      'allocations', coalesce((select jsonb_agg(jsonb_build_object('invoiceId', b."invoice_id", 'source', b."source", 'amount', b."amount"::text, 'discount', b."discount"::text,
          'paymentId', b."payment_id", 'discountPaymentId', b."discount_payment_id", 'allocatedOn', b."allocated_on", 'unallocatedAt', b."unallocated_at") order by b."created_at", b."id")
        from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference), '[]'::jsonb)) || jsonb_build_object('credited', coalesce((
      select (y."metadata" ->> 'amount') from "better_supabase"."ledger_transactions" y
      where y."tenant_id" = v_tenant and y."idempotency_key" = 'invoice-party-payment:' || v_reference), '0'));
  end if;
  select coalesce(sum((x.value ->> 'amount')::bigint), 0) into v_sum from jsonb_array_elements(v_allocations) x;
  if v_use_credit then
    v_amount := v_sum;
  elsif v_sum > v_amount then
    raise exception 'the allocations add up to more than the payment' using errcode = '23514', hint = 'INVOICE_ALLOCATIONS_TOO_LARGE';
  end if;
  v_remainder := v_amount - v_sum;
  if v_supplier and v_remainder > 0 then
    raise exception 'a supplier payment is allocated in full; lower the payment or allocate the rest' using errcode = '23514', hint = 'INVOICE_ALLOCATIONS_REMAINDER';
  end if;
  if allocate_payment.actor is not null then
    if jsonb_typeof(allocate_payment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(allocate_payment.actor ->> 'ip', '')::inet, nullif(allocate_payment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(allocate_payment.actor::text, '') else coalesce(nullif(allocate_payment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  for v_alloc in
    select (x.value ->> 'invoiceId')::uuid as invoice, (x.value ->> 'amount')::bigint as amount,
      coalesce((x.value ->> 'takeDiscount')::boolean, true) as take
    from jsonb_array_elements(v_allocations) with ordinality x
    order by x.ordinality
  loop
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_alloc.invoice and x."tenant_id" = v_tenant
      and (x."company_id"::text = v_party or x."contact_id"::text = v_party) and (x."direction" = 'purchase') = v_supplier
    for update;
    if v_row."id" is null then
      raise exception 'an allocation names no invoice of this party and side' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
    if v_row."kind" <> 'invoice' or v_row."status" not in ('issued', 'partially_paid') then
      raise exception 'only an open invoice takes an allocation' using errcode = '55000', hint = 'INVOICE_NOT_PAYABLE';
    end if;
    if v_row."currency"::text <> v_currency then
      raise exception 'an allocation must be in the invoice''s currency' using errcode = '22023', hint = 'INVOICE_CURRENCY_MISMATCH';
    end if;
    v_balance := (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total");
    if v_alloc.amount > v_balance then
      raise exception 'an allocation is more than the invoice''s balance' using errcode = '23514', hint = 'INVOICE_ALLOCATION_TOO_LARGE';
    end if;
    v_early := coalesce(v_row."discount_amount_early", 0);
    v_due := v_row."discount_due_on";
    v_discount := 0;
    if v_alloc.take and v_early > 0 and v_due is not null and v_received <= v_due
      and v_alloc.amount < v_balance and v_alloc.amount >= v_balance - v_early then
      v_discount := v_balance - v_alloc.amount;
    end if;
    v_ref := v_reference || '/' || v_alloc.invoice::text;
    v_was := v_row."status";
    if v_use_credit then
      select a."id" into v_account from "better_supabase"."ledger_accounts" a
      where a."tenant_id" = v_tenant and a."code" = 'invoices:credit:' || v_party || ':' || v_row."currency"
      for update;
      if v_account is null or v_alloc.amount > coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = v_account), 0) then
        raise exception 'the party doesn''t have this much credit in the invoice''s currency' using errcode = '23514', hint = 'INVOICE_CREDIT_INSUFFICIENT';
      end if;
      if exists (select 1 from "better_supabase"."ledger_transactions" y where y."tenant_id" = v_tenant and y."idempotency_key" = 'invoice-payment:' || v_ref) then
        raise exception 'this reference already recorded a payment on the invoice; apply the credit under a new reference' using errcode = '55000', hint = 'INVOICE_ALLOCATION_REFERENCE_USED';
      end if;
      v_pay := "better_supabase"."ledger_post"(v_tenant, 'invoice.credit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'receivable',
      'invoice:' || v_row."id"::text, 'Receivable ' || coalesce(v_row."identifier", v_row."id"::text),
      v_row."currency"::text, 0::smallint, 'invoices', v_row."id"::text,
      null, true, 'invoices.read', 'invoices', null), 'amount', -v_alloc.amount),
          jsonb_build_object('account', v_account, 'amount', v_alloc.amount)),
        'invoices', v_row."id"::text, null, 'invoice-payment:' || v_ref, v_received::timestamptz,
        jsonb_strip_nulls(jsonb_build_object('invoiceId', v_row."id", 'method', 'credit', 'partyId', v_party, 'reference', v_ref)));
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + v_alloc.amount),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
    else
      perform "better_supabase"."record_invoice_payment"(v_row."id", v_alloc.amount, v_currency, v_received::timestamptz,
        v_method, v_ref, v_note, allocate_payment.actor, null);
      select y."id" into v_pay from "better_supabase"."ledger_transactions" y where y."tenant_id" = v_tenant and y."idempotency_key" = 'invoice-payment:' || v_ref;
      select * into v_row from "better_supabase"."invoices" x where x."id" = v_alloc.invoice;
    end if;
    if v_discount > 0 then
      v_disc := "better_supabase"."ledger_post"(v_tenant, 'invoice.discount',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'receivable',
      'invoice:' || v_row."id"::text, 'Receivable ' || coalesce(v_row."identifier", v_row."id"::text),
      v_row."currency"::text, 0::smallint, 'invoices', v_row."id"::text,
      null, true, 'invoices.read', 'invoices', null), 'amount', -v_discount),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_tenant, 'discount',
      'invoices:discount:' || case when v_row."direction" = 'purchase' then 'purchase' else 'sales' end || ':' || v_row."currency"::text,
      'Early payment discount ' || v_row."currency"::text, v_row."currency"::text, 0::smallint, null, null,
      null, true, 'invoices.read', 'invoices', null), 'amount', v_discount)),
        'invoices', v_row."id"::text, null, 'invoice-discount:' || v_ref, v_received::timestamptz,
        jsonb_strip_nulls(jsonb_build_object('invoiceId', v_row."id", 'method', 'early_payment_discount', 'reference', v_ref, 'partyId', v_party)));
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + v_discount),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
      if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_discount', v_disc::text);
  end if;
      perform "better_supabase".emit_event('invoice.discount_applied', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', v_reference, 'paymentId', v_disc, 'discount', v_discount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.discount_applied:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.discount_applied',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice discount_applied',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', v_reference, 'paymentId', v_disc, 'discount', v_discount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.discount_applied:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    else
      v_disc := null;
    end if;
    insert into "better_supabase"."invoice_allocations" ("tenant_id", "reference", "party_id", "invoice_id", "source", "amount", "discount", "payment_id", "discount_payment_id", "allocated_on", "created_by")
    values (v_tenant, v_reference, v_party, v_row."id", case when v_use_credit then 'credit' else 'payment' end, v_alloc.amount, v_discount, v_pay, v_disc, v_received, auth.uid());
    perform "better_supabase".emit_event('invoice.allocated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', v_reference, 'paymentId', v_pay, 'partyId', v_party, 'amount', v_alloc.amount::text, 'discount', v_discount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.allocated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.allocated',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice allocated',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', v_reference, 'paymentId', v_pay, 'partyId', v_party, 'amount', v_alloc.amount::text, 'discount', v_discount::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.allocated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    if v_row."status" = 'paid' and v_was <> 'paid' and (v_use_credit or v_discount > 0) then
      perform "better_supabase".emit_event('invoice.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'total', v_row."total"::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.paid:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
    end if;
  end loop;
  if v_remainder > 0 then
    v_credit := "better_supabase"."ledger_post"(v_tenant, 'invoice.party_payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_tenant, 'cash', 'invoices:cash:' || v_currency,
      'Invoice payments ' || v_currency, v_currency, 0::smallint, null, null,
      null, true, 'invoices.read', 'invoices', null), 'amount', v_remainder),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_tenant, 'credit', 'invoices:credit:' || v_party || ':' || v_currency,
      'Credit ' || v_party || ' ' || v_currency, v_currency, 0::smallint, 'invoice_party', v_party,
      null, true, 'invoices.read', 'invoices', null), 'amount', -v_remainder)),
      'invoices', v_party, null, 'invoice-party-payment:' || v_reference, v_received::timestamptz,
      jsonb_strip_nulls(jsonb_build_object('partyId', v_party, 'currency', v_currency, 'method', v_method,
        'reference', v_reference, 'note', v_note, 'amount', v_remainder::text)));
    if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('invoice_party_payment', v_credit::text);
  end if;
    v_credited := v_remainder;
  end if;
  return jsonb_build_object(
      'reference', v_reference,
      'currency', (select min(x."currency"::text) from "better_supabase"."invoices" x join "better_supabase"."invoice_allocations" b on b."invoice_id" = x."id" where b."tenant_id" = v_tenant and b."reference" = v_reference),
      'partyId', (select min(b."party_id") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference),
      'allocated', coalesce((select sum(b."amount") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference and b."unallocated_at" is null), 0)::text,
      'discount', coalesce((select sum(b."discount") from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference and b."unallocated_at" is null), 0)::text,
      'allocations', coalesce((select jsonb_agg(jsonb_build_object('invoiceId', b."invoice_id", 'source', b."source", 'amount', b."amount"::text, 'discount', b."discount"::text,
          'paymentId', b."payment_id", 'discountPaymentId', b."discount_payment_id", 'allocatedOn', b."allocated_on", 'unallocatedAt', b."unallocated_at") order by b."created_at", b."id")
        from "better_supabase"."invoice_allocations" b where b."tenant_id" = v_tenant and b."reference" = v_reference), '[]'::jsonb)) || jsonb_build_object('credited', v_credited::text);
end;
$$;

revoke execute
  on function "better_supabase"."allocate_payment"(uuid, jsonb, jsonb, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."allocate_payment"(uuid, jsonb, jsonb, jsonb)
  to authenticated, service_role;

-- Undoes allocate_payment for a reference: each cash payment, credit draw and
-- discount of it is reversed on the ledger, so the invoices reopen with their
-- balance and the credit is restored. The unallocated rest of a customer
-- payment stays the party's credit, and a reference can't be allocated again.
-- Needs the permission to reverse payments.
create or replace function "better_supabase"."unallocate_payment" (
  tenant    uuid,
  reference text,
  actor     jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := unallocate_payment.tenant;
  v_alloc "better_supabase"."invoice_allocations"%rowtype;
  v_row "better_supabase"."invoices";
  v_reversal uuid;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', unallocate_payment.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to reverse payments in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if unallocate_payment.actor is not null then
    if jsonb_typeof(unallocate_payment.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(unallocate_payment.actor ->> 'ip', '')::inet, nullif(unallocate_payment.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'INVOICE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(unallocate_payment.actor::text, '') else coalesce(nullif(unallocate_payment.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  for v_alloc in
    select * from "better_supabase"."invoice_allocations" b
    where b."tenant_id" = v_tenant and b."reference" = unallocate_payment.reference and b."unallocated_at" is null
    order by b."created_at" desc, b."id"
    for update
  loop
    if v_alloc."discount_payment_id" is not null then
      select * into v_row from "better_supabase"."invoices" x where x."id" = v_alloc."invoice_id" for update;
      v_reversal := "better_supabase"."ledger_post"(v_row."tenant_id", 'invoice.payment_reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_alloc."discount_payment_id"),
    'invoices', v_row."id"::text, null, null, null,
    (select y."metadata" from "better_supabase"."ledger_transactions" y where y."id" = v_alloc."discount_payment_id") || jsonb_strip_nulls(jsonb_build_object('reversal', true, 'reason', 'Unallocated')),
    v_alloc."discount_payment_id");
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + (-v_alloc."discount")),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
      perform "better_supabase"."accounting_reverse_source"(v_row."tenant_id", 'invoice_discount', v_alloc."discount_payment_id"::text);
    end if;
    if v_alloc."source" = 'credit' then
      select * into v_row from "better_supabase"."invoices" x where x."id" = v_alloc."invoice_id" for update;
      v_reversal := "better_supabase"."ledger_post"(v_row."tenant_id", 'invoice.payment_reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_alloc."payment_id"),
    'invoices', v_row."id"::text, null, null, null,
    (select y."metadata" from "better_supabase"."ledger_transactions" y where y."id" = v_alloc."payment_id") || jsonb_strip_nulls(jsonb_build_object('reversal', true, 'reason', 'Unallocated')),
    v_alloc."payment_id");
  update "better_supabase"."invoices" x set
    "paid_total" = greatest(coalesce(-(select sum(e."amount") from "better_supabase"."ledger_entries" e where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), 0), x."paid_total" + (-v_alloc."amount")),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" in ('issued', 'partially_paid', 'paid') then
    update "better_supabase"."invoices" x set
      "status" = case
      when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then 'paid'
      when x."paid_total" > 0 then 'partially_paid'
      else 'issued' end,
      "paid_at" = case when (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") <= 0 then coalesce(x."paid_at", now()) end
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
    else
      perform "better_supabase"."reverse_invoice_payment"(v_alloc."payment_id", 'Unallocated', unallocate_payment.actor);
    end if;
    update "better_supabase"."invoice_allocations" b set "unallocated_at" = now() where b."id" = v_alloc."id";
    select * into v_row from "better_supabase"."invoices" x where x."id" = v_alloc."invoice_id";
    perform "better_supabase".emit_event('invoice.unallocated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', unallocate_payment.reference, 'amount', v_alloc."amount"::text, 'discount', v_alloc."discount"::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.unallocated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.unallocated',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice unallocated',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'reference', unallocate_payment.reference, 'amount', v_alloc."amount"::text, 'discount', v_alloc."discount"::text, 'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text),
    idempotency_key => 'invoice.unallocated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, '')
  );
    v_count := v_count + 1;
  end loop;
  if v_count = 0 then
    raise exception 'no allocation with this reference is active' using errcode = 'P0002', hint = 'INVOICE_ALLOCATION_NOT_FOUND';
  end if;
  return jsonb_build_object('reference', unallocate_payment.reference, 'unallocated', v_count);
end;
$$;

revoke execute
  on function "better_supabase"."unallocate_payment"(uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."unallocate_payment"(uuid, text, jsonb)
  to authenticated, service_role;

-- Links an existing ledger line, or an imported receipt, to an invoice.
-- It writes the allocation and the paid total and posts nothing.
create or replace function "better_supabase"."allocate_existing" (
  tenant       uuid,
  invoice      uuid,
  reference    text,
  amount       bigint,
  party        text,
  allocated_on date   default current_date,
  ledger_entry uuid   default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_reference text := nullif(btrim(allocate_existing.reference), '');
  v_party text := nullif(btrim(allocate_existing.party), '');
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', allocate_existing.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to record payments in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if v_reference is null or v_party is null or coalesce(allocate_existing.amount, 0) <= 0 then
    raise exception 'an imported allocation needs a reference, a party and a positive amount' using errcode = '22023', hint = 'INVOICE_ALLOCATIONS_INVALID';
  end if;
  select * into v_row from "better_supabase"."invoices" x
  where x."id" = allocate_existing.invoice and x."tenant_id" = allocate_existing.tenant
  for update;
  if v_row."id" is null then
    raise exception 'no such invoice you can edit' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  select b."id" into v_id from "better_supabase"."invoice_allocations" b
  where b."tenant_id" = allocate_existing.tenant and b."reference" = v_reference and b."invoice_id" = v_row."id";
  if v_id is not null then
    return jsonb_build_object('id', v_id, 'invoiceId', v_row."id", 'reference', v_reference, 'created', false);
  end if;
  insert into "better_supabase"."invoice_allocations" ("tenant_id", "reference", "party_id", "invoice_id", "source", "amount", "payment_id", "allocated_on")
  values (allocate_existing.tenant, v_reference, v_party, v_row."id", 'import', allocate_existing.amount, allocate_existing.ledger_entry, coalesce(allocate_existing.allocated_on, current_date))
  returning "id" into v_id;
  update "better_supabase"."invoices" x set
    "paid_total" = x."paid_total" + allocate_existing.amount,
    "paid_at" = coalesce(x."paid_at", allocate_existing.allocated_on::timestamptz),
    "status" = case when x."paid_total" + allocate_existing.amount >= x."total" then 'paid' else 'partially_paid' end
  where x."id" = v_row."id";
  return jsonb_build_object('id', v_id, 'invoiceId', v_row."id", 'reference', v_reference, 'created', true);
end;
$$;

revoke execute
  on function "better_supabase"."allocate_existing"(uuid, uuid, text, bigint, text, date, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."allocate_existing"(uuid, uuid, text, bigint, text, date, uuid)
  to authenticated, service_role;

-- The import target of an allocation that already exists on the ledger.
-- item.data is { invoiceId, reference, amount, party, allocatedOn?, ledgerEntryId? }.
create or replace function "better_supabase"."import_allocation" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := (import_allocation.item ->> 'tenant')::uuid;
  v_data jsonb := import_allocation.item -> 'data';
  v_invoice uuid := coalesce(nullif(v_data ->> 'invoiceId', ''), nullif(import_allocation.item -> 'resolved' ->> 'invoice', ''), import_allocation.subject_id)::uuid;
  v_result jsonb;
begin
  v_result := "better_supabase"."allocate_existing"(
    v_tenant,
    v_invoice,
    coalesce(nullif(v_data ->> 'reference', ''), import_allocation.item ->> 'key'),
    (v_data ->> 'amount')::bigint,
    v_data ->> 'party',
    nullif(v_data ->> 'allocatedOn', '')::date,
    nullif(v_data ->> 'ledgerEntryId', '')::uuid
  );
  return jsonb_build_object('subjectId', v_result ->> 'id', 'updatedAt', now(), 'warnings', '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."import_allocation"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."import_allocation"(uuid, jsonb, text) to service_role;

-- Recounts the totals of issued invoices (not drafts or voided ones) with the
-- credit restriction of their payment terms, for invoices issued before the
-- totals followed it. invoice_ids null means every issued invoice of the
-- organization. dry_run (the default) writes nothing. An invoice whose stored
-- totals already match is left alone, so a second run changes nothing. It
-- never changes a number, an issue date or a status. The result lists the
-- invoices that differ with their old and new totals and balance, and says
-- whether a posted accounting entry books the old amounts: the entry is not
-- touched, and it needs a correcting entry. Each corrected invoice gets an
-- audit entry as a system correction; options.correctionEvents also sends an
-- event. Needs invoices.manage.
create or replace function "better_supabase"."recompute_invoice_totals" (
  tenant      uuid,
  invoice_ids uuid[]  default null,
  dry_run     boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."invoices";
  v_old jsonb;
  v_new jsonb;
  v_balance bigint;
  v_balance_after bigint;
  v_entry uuid;
  v_entry_number text;
  v_period text;
  v_detail jsonb;
  v_ledger jsonb;
  v_items jsonb := '[]'::jsonb;
  v_checked integer := 0;
  v_changed integer := 0;
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', recompute_invoice_totals.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to manage invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."invoices" x
    where x."tenant_id" = recompute_invoice_totals.tenant
      and x."status" not in ('draft', 'void')
      and (recompute_invoice_totals.invoice_ids is null or x."id" = any (recompute_invoice_totals.invoice_ids))
    order by x."created_at", x."id"
    for update
  loop
    v_checked := v_checked + 1;
    v_old := jsonb_build_object('listTotal', v_row."list_total"::text, 'discountTotal', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'taxTotal', v_row."tax_total"::text, 'total', v_row."total"::text);
    v_balance := (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total");
    begin
      perform "better_supabase"."issue_invoice_tax"(v_row."id", v_row."issued_on");
      perform "better_supabase"."set_invoice_lines_recount"(v_row."id");
      select jsonb_build_object('listTotal', x."list_total"::text, 'discountTotal', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'taxTotal', x."tax_total"::text, 'total', x."total"::text), (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total") into v_new, v_balance_after
      from "better_supabase"."invoices" x where x."id" = v_row."id";
      if v_new = v_old then
        raise exception using errcode = 'P0BSB', message = 'unchanged';
      end if;
      if recompute_invoice_totals.dry_run then
        raise exception using errcode = 'P0BSB', message = 'dry run';
      end if;
    exception
      when sqlstate 'P0BSB' then
        null;
    end;
    if v_new = v_old then
      continue;
    end if;
    v_changed := v_changed + 1;
    v_entry := null;
    v_entry_number := null;
    v_period := null;
    select e."id", e."number", p."status"
      into v_entry, v_entry_number, v_period
    from "better_supabase"."accounting_entries" e
    left join "better_supabase"."accounting_periods" p on p."id" = e."period_id"
    where e."tenant_id" = v_row."tenant_id"
      and e."source_type" = 'invoice'
      and e."source_id" = v_row."id"::text
      and e."status" = 'posted';
    v_ledger := jsonb_build_object('posted', v_entry is not null, 'entryId', v_entry, 'entryNumber', v_entry_number,
      'periodStatus', v_period, 'needsCorrectingEntry', v_entry is not null);
    v_detail := jsonb_build_object('correction', 'credit_restriction', 'old', v_old, 'new', v_new, 'ledger', v_ledger);
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'invoiceId', v_row."id", 'identifier', v_row."identifier", 'currency', v_row."currency", 'status', v_row."status",
      'old', v_old, 'new', v_new, 'balance', v_balance::text, 'balanceAfter', v_balance_after::text,
      'ledger', v_ledger));
    if not recompute_invoice_totals.dry_run then
      perform better_supabase.audit_event(
    event_type => 'invoice.totals_corrected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice totals corrected (system correction)',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => v_detail
  );
      
    end if;
  end loop;
  return jsonb_build_object('dryRun', recompute_invoice_totals.dry_run, 'checked', v_checked, 'changed', v_changed,
    'applied', case when recompute_invoice_totals.dry_run then 0 else v_changed end, 'invoices', v_items);
end;
$$;

revoke execute
  on function "better_supabase"."recompute_invoice_totals"(uuid, uuid[], boolean)
  from public, anon;

grant execute
  on function "better_supabase"."recompute_invoice_totals"(uuid, uuid[], boolean)
  to authenticated, service_role;

create or replace function "better_supabase"."clone_invoice" (
  source    uuid,
  overrides jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_src "better_supabase"."invoices";
  v_created jsonb;
  v_id uuid;
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_src from "better_supabase"."invoices" x where x."id" = clone_invoice.source;
  if not found then
    raise exception 'no such invoice' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_src."tenant_id", 'invoices.read'), false)) then
    raise exception 'no such invoice' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  v_tenant := coalesce(nullif(coalesce(clone_invoice.overrides, '{}'::jsonb) ->> 'tenantId', '')::uuid, v_src."tenant_id");
  if v_tenant is distinct from v_src."tenant_id" and not ((auth.role() = 'service_role') or false) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_invoice_clone"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using clone_invoice.source, clone_invoice.overrides;
    end if;
  end;
  v_created := "better_supabase"."create_invoice"(v_tenant, jsonb_strip_nulls(jsonb_build_object('note', v_src."note", 'termsDays', v_src."terms_days", 'pricesIncludeTax', v_src."prices_include_tax", 'discountBps', v_src."discount_bps", 'discountAmount', v_src."discount_amount", 'depositBps', v_src."deposit_bps", 'depositAmount', v_src."deposit_amount", 'company', case when v_src."company_id" is null then null else jsonb_build_object('type', v_src."company_type", 'id', v_src."company_id") end, 'contact', case when v_src."contact_id" is null then null else jsonb_build_object('type', v_src."contact_type", 'id', v_src."contact_id") end, 'title', v_src."title", 'currency', v_src."currency", 'templateId', null, 'sourceTemplateId', null)) || (coalesce(clone_invoice.overrides, '{}'::jsonb) - 'templateId') || jsonb_strip_nulls(jsonb_build_object('templateId', null, 'sourceTemplateId', null)), null);
  v_id := (v_created ->> 'id')::uuid;
  insert into "better_supabase"."invoice_lines"
  select (jsonb_populate_record(null::"better_supabase"."invoice_lines", to_jsonb(l) || jsonb_build_object('id', gen_random_uuid(), 'parent_id', v_id, 'tenant_id', v_tenant))).*
  from "better_supabase"."invoice_lines" l where l."parent_id" = clone_invoice.source;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_invoice_clone"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using v_id, clone_invoice.source, clone_invoice.overrides;
    else
      v_hook := to_regprocedure('"public"."after_invoice_clone"(uuid)');
      if v_hook is not null then
        execute format('select %s($1::uuid)', v_hook::oid::regproc)
          using v_id;
      end if;
    end if;
  end;
  return (select to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'paid_total', x."paid_total"::text, 'credited_total', x."credited_total"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text, 'deposit_amount', x."deposit_amount"::text, 'discount_amount', x."discount_amount"::text, 'discount_amount_early', x."discount_amount_early"::text) || jsonb_build_object(
      'balance', (x."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0) - x."credited_total" - x."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = x."id"), '[]'::jsonb),
      'overdue', x."status" in ('issued', 'partially_paid') and x."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = x."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = x."tenant_id" and a."code" = 'invoice:' || x."id"::text)), '[]'::jsonb)) from "better_supabase"."invoices" x where x."id" = v_id);
end;
$$;

revoke execute on function "better_supabase"."clone_invoice"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."clone_invoice"(uuid, jsonb)
  to authenticated, service_role;

-- Bills a work item's materials on a draft sales invoice: each billable,
-- uninvoiced material line with a unit amount and a positive quantity (or
-- only those in line_ids) becomes an invoice line in the invoice's currency,
-- and is marked invoiced with that line's id as its invoice_ref. Every line
-- must qualify, or nothing changes. Needs the invoices update permission on
-- the invoice and the tasks write permission on the work item, which must be
-- in the invoice's organization. Returns the invoice and the pairs of
-- { materialLineId, invoiceLineId }.
create or replace function "better_supabase"."invoice_task_materials" (
  invoice  uuid,
  task     uuid,
  line_ids uuid[] default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
  perform "better_supabase".emit_event('invoice.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, 'invoice.updated:' || v_row."id"::text || ':' || coalesce(v_row."updated_at"::text, ''), 'better-supabase/invoices');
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
$$;

revoke execute
  on function "better_supabase"."invoice_task_materials"(uuid, uuid, uuid[])
  from public, anon;

grant execute
  on function "better_supabase"."invoice_task_materials"(uuid, uuid, uuid[])
  to authenticated, service_role;

-- Invoices several delivered sources for one billing party. party is { type, id }
-- (the company or contact invoiced). source_refs is a list of
--   { type: "order", id, lines?: [{ id, quantity }] }  the delivered, unreturned quantity of
--     the order's lines, or of the listed lines up to the quantity given,
--   { type: "shipment", id }  a delivered shipment of an order: its outbound lines at
--     the order lines' prices, and
--   { type: "time", scope?: { subject, userId, starts, ends, entryIds, groupBy } }  unbilled
--     billable time at its rates.
-- The sources split into one draft invoice per billing party and currency (and prices
-- with or without tax); invoice_line_sources keeps what each line bills, so a source is
-- invoiced once: calling again returns it in skipped (reason invoiced) and writes nothing.
-- Units that may be the same as units another source delivered are not billed and come back
-- in skipped with their quantity (overlap), as do units shipped above what was ordered
-- (not_ordered). A voided invoice releases its sources. options: title, attrs (to create_invoice: termsDays, note,
-- legalEntityId and the extra columns; payment terms follow the party's). Not in import mode.
create or replace function "better_supabase"."invoice_from_sources" (
  tenant      uuid,
  party       jsonb,
  source_refs jsonb,
  options     jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
  if exists (select 1 from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') group by e.value ->> 'type', lower(e.value ->> 'id') having count(*) > 1) then
    raise exception 'each order or shipment is listed once; put every line of an order in its lines' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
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
  with so as materialized (
    select o."id" as id from "better_supabase"."orders" o
    where o."tenant_id" = invoice_from_sources.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected" and o."id" = any (array((select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') union
      select case when sh."subject_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then sh."subject_id"::uuid end from "better_supabase"."shipments" sh
      where sh."id" in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment') and sh."tenant_id" = invoice_from_sources.tenant and sh."subject_type" = 'order'))
  ), sp as materialized (
    select sh."id" as source_id, coalesce(sh."reference", sh."id"::text) as ref, sl."id" as source_line, so.id as order_id,
      sl."variant_id"::text as item, sl."quantity"::numeric as quantity,
      greatest(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0)::numeric, 0) as left_over,
      al.order_line as order_line
    from so
    join "better_supabase"."shipments" sh on sh."tenant_id" = invoice_from_sources.tenant and sh."subject_id" = so.id::text and sh."subject_type" = 'order' and sh."status" = 'delivered'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    left join lateral (select case when al."line_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then al."line_id"::uuid end as order_line from "better_supabase"."stock_allocations" al
      where al."id" = sl."allocation_id" and al."tenant_id" = invoice_from_sources.tenant and al."document_type" = 'order' and al."document_id" = so.id::text) al on true
  ), ln as (
    select l."id" as id, so.id as order_id, coalesce(l."variant_id", l."id")::text as item, l."position" as pos,
      l."quantity"::numeric as ordered, l."quantity_returned"::numeric as returned,
      (case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end)::numeric as fulfilled,
      coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done,
      coalesce((select sum(sp.quantity) from sp where sp.order_line = l."id"), 0) as shipped,
      greatest(coalesce((select sum(al."fulfilled" - coalesce((select sum(xl."quantity") from "better_supabase"."shipment_lines" xl join "better_supabase"."shipments" xs on xs."id" = xl."shipment_id"
        where xl."allocation_id" = al."id" and xl."direction" = 'outbound' and xs."status" not in ('draft', 'cancelled')), 0))
        from "better_supabase"."stock_allocations" al where al."tenant_id" = invoice_from_sources.tenant and al."document_type" = 'order' and al."document_id" = so.id::text and al."line_id" = l."id"::text), 0), 0)::numeric as other_stock
    from so join "better_supabase"."order_lines" l on l."order_id" = so.id
  ), base as (
    select ln.*, least(ln.ordered, greatest(ln.fulfilled, ln.shipped + least(ln.fulfilled, ln.other_stock))) as sure,
      coalesce((select sum(sp.quantity) from sp where sp.order_id = ln.order_id and sp.item = ln.item), 0) as item_shipped
    from ln
  ), item as (
    select base.*, sum(base.ordered) over w as item_ordered, sum(base.fulfilled) over w as item_fulfilled, sum(base.sure) over w as item_sure,
      sum(base.returned + base.done) over w as item_gone,
      coalesce(sum(base.ordered - base.sure) over (w order by base.pos, base.id rows between unbounded preceding and 1 preceding), 0) as room_before
    from base window w as (partition by base.order_id, base.item)
  ), op as materialized (
    -- Units no order line is known for go to the lines of the variant in order.
    select item.*, v.units, item.item_shipped > item.item_ordered as over,
      greatest(item.sure + greatest(least(item.ordered - item.sure, v.units - item.item_sure - item.room_before), 0) - item.returned - item.done, 0) as line_open,
      greatest(v.units - item.item_gone, 0) as item_open,
      case when item.item_shipped > item.item_ordered then item.item_shipped - item.item_ordered
        else least(item.item_ordered, item.item_fulfilled + item.item_shipped) - v.units end as gap
    from item cross join lateral (select greatest(item.item_sure, least(item.item_ordered, item.item_shipped)) as units) v
  ), known as (
    select ''::text as part, 1 as rank, 'order'::text as source_type, op.order_id as source_id, op.id as source_line, null::text as ref, op.order_id, op.item, op.id as order_line,
      op.line_open, op.item_open, asked.qty as requested, least(op.line_open, op.item_open) as avail
    from op
    left join lateral (select x.value -> 'lines' as lines from jsonb_array_elements(v_refs) x
      where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id) r0 on true
    left join lateral (select sum((w ->> 'quantity')::numeric) as qty from jsonb_array_elements(r0.lines) w
      where (w ->> 'id')::uuid = op.id) asked on true
    where op.order_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') and (r0.lines is null or asked.qty is not null)
    union all
    select ''::text, 2, 'shipment', sp.source_id, sp.source_line, sp.ref, sp.order_id, op.item, op.id, op.line_open, op.item_open, null, sp.left_over
    from sp join op on op.id = sp.order_line where true and sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), by_line as (
    select known.*, w.want, coalesce(sum(w.want) over (partition by known.part, known.order_line
      order by known.rank, known.source_id, known.source_line rows between unbounded preceding and 1 preceding), 0) as before
    from known cross join lateral (select least(coalesce(known.requested, known.avail), known.avail) as want) w
  ), by_item as (
    select by_line.*, g.granted, coalesce(sum(g.granted) over (partition by by_line.part, by_line.order_id, by_line.item
      order by by_line.rank, by_line.source_id, by_line.source_line rows between unbounded preceding and 1 preceding), 0) as item_before
    from by_line cross join lateral (select greatest(least(by_line.want, by_line.line_open - by_line.before), 0) as granted) g
  ), first as materialized (
    select by_item.*, greatest(least(by_item.granted, by_item.item_open - by_item.item_before), 0) as qty from by_item
  ), loose as (
    select ''::text as part, sp.source_id, sp.source_line, sp.ref, sp.order_id, sp.item, sp.left_over,
      coalesce(sum(sp.left_over) over (partition by sp.order_id, sp.item order by sp.source_id, sp.source_line rows between unbounded preceding and 1 preceding), 0) as lo
    from sp where not exists (select 1 from op where op.id = sp.order_line) and sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), room as (
    select p.part, op.order_id, op.item, op.id, op.pos, r.open,
      coalesce(sum(r.open) over (partition by p.part, op.order_id, op.item order by op.pos, op.id rows between unbounded preceding and 1 preceding), 0) as lo,
      op.item_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_id = op.order_id and first.item = op.item), 0) as item_left
    from (select distinct loose.part, loose.order_id, loose.item from loose) p
    join op on op.order_id = p.order_id and op.item = p.item
    cross join lateral (select op.line_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_line = op.id), 0) as open) r
  ), taken as materialized (
    select first.part, first.rank, first.source_type, first.source_id, first.source_line, first.ref, first.order_line, first.requested, first.avail, first.qty
    from first where first.qty > 0 or first.requested is not null
    union all
    select loose.part, 3, 'shipment', loose.source_id, loose.source_line, loose.ref, room.id, null, loose.left_over, q.qty
    from loose join room on room.part = loose.part and room.order_id = loose.order_id and room.item = loose.item
    cross join lateral (select least(loose.lo + loose.left_over, room.lo + room.open, room.item_left) - greatest(loose.lo, room.lo) as qty) q
    where q.qty > 0
  ), rest as (
    select 1 as rank, op.order_id as source_id, null::uuid as source_line, op.order_id, op.item, max(op.gap) as quantity, max(op.gap) as gap, bool_or(op.over) as over
    from op where op.order_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') and not exists (
      select 1 from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id and x.value -> 'lines' is not null)
    group by op.order_id, op.item
    union all
    select 2, sp.source_id, sp.source_line, sp.order_id, sp.item,
      greatest(sp.left_over - coalesce((select sum(x.qty) from taken x where x.source_type = 'shipment' and x.source_line = sp.source_line), 0), 0),
      coalesce(g.gap, sp.quantity), coalesce(g.over, true)
    from sp left join lateral (select max(op.gap) as gap, bool_or(op.over) as over from op where op.order_id = sp.order_id and op.item = sp.item) g on true
    where sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), gaps as (
    select case rest.rank when 1 then 'order' else 'shipment' end as source_type, rest.source_id, rest.over,
      greatest(least(rest.quantity, rest.gap - coalesce(sum(rest.quantity) over (partition by rest.order_id, rest.item
        order by rest.rank, rest.source_id, rest.source_line rows between unbounded preceding and 1 preceding), 0)), 0) as quantity
    from rest
  ), billable as (
    select taken.*, coalesce(sum(taken.qty) over (partition by taken.part, taken.order_line
      order by taken.rank, taken.source_id, taken.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from taken
  )
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    v.ref, l."position" as pos, l."title" || ' (' || v.ref || ')' as description, r.qty, r.avail, r.requested,
    l."unit_amount" as "unitAmount",
    (round(l."discount"::numeric * (op.done + r.earlier + r.qty) / op.ordered) - round(l."discount"::numeric * (op.done + r.earlier) / op.ordered))::bigint as "discountAmount",
    case when v.net > 0 then round(l."tax" * 10000.0 / v.net)::integer else 0 end as "taxRateBps",
    l."tax_code_id" as "taxCodeId", l."variant_id" as variant,
    l."billing_party" as "billingParty", l."billing_party_id" as "billingPartyId",
    l."billing_account_id" as "billingAccountId", l."unit_cost" as "unitCost",
    o."currency"::text as currency, o."tax_inclusive" as "taxInclusive", o."buyer" as buyer, null::text as reason
  from billable r
  join op on op.id = r.order_line
  join "better_supabase"."order_lines" l on l."id" = op.id
  join "better_supabase"."orders" o on o."id" = op.order_id
  cross join lateral (select coalesce(r.ref, o."number"::text) as ref, case when o."tax_inclusive" then l."total" - l."tax" else l."total" end as net) v
  union all
  select gaps.source_type, gaps.source_id, null, null, null, null, null, 0, sum(gaps.quantity), null, null, null, null, null, null, null, null, null, null, null, null, null,
    case when gaps.over then 'not_ordered' else 'overlap' end
  from gaps where gaps.quantity > 0 group by gaps.source_type, gaps.source_id, gaps.over) c;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' = 'time' loop
    v_time := "better_supabase"."time_lines_for_invoice"(invoice_from_sources.tenant, coalesce(v_ref -> 'scope', '{}'::jsonb), coalesce(coalesce(v_ref -> 'scope', '{}'::jsonb) ->> 'groupBy', 'subject'));
    v_cand := v_cand || coalesce((select jsonb_agg(jsonb_build_object(
        'sourceType', 'time', 'sourceId', null, 'description', x.value ->> 'description', 'qty', (x.value ->> 'quantity')::numeric,
        'avail', (x.value ->> 'quantity')::numeric, 'unitAmount', (x.value ->> 'unitAmount')::bigint, 'discountAmount', 0, 'taxRateBps', 0,
        'billingParty', 'customer', 'currency', x.value ->> 'currency', 'taxInclusive', false, 'entryIds', x.value -> 'entryIds')
        order by x.ordinality) from jsonb_array_elements(v_time) with ordinality x(value, ordinality)), '[]'::jsonb);
    v_time_seen := v_time_seen + 1;
  end loop;
  if v_time_seen > 1 and exists (
    select 1 from jsonb_array_elements(v_cand) e cross join lateral jsonb_array_elements_text(e.value -> 'entryIds') x(id)
    where e.value ->> 'sourceType' = 'time' group by x.id having count(*) > 1) then
    raise exception 'two time sources cover the same entry' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'requested' is not null
    and (e.value ->> 'requested')::numeric > (e.value ->> 'avail')::numeric and (e.value ->> 'avail')::numeric > 0) then
    raise exception 'a line is invoiced for more than is delivered and not yet invoiced' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where jsonb_typeof(e.value -> 'buyer') = 'object' and e.value -> 'buyer' ->> 'id' is not null
    and (e.value -> 'buyer' ->> 'id') is distinct from (invoice_from_sources.party ->> 'id')
    and (e.value ->> 'qty')::numeric > 0) then
    raise exception 'an order was placed by another buyer than the party' using errcode = '22023', hint = 'INVOICE_SOURCE_PARTY';
  end if;
  select coalesce(jsonb_agg(x.entry), '[]'::jsonb) into v_skipped from (
    select jsonb_build_object('type', r.value ->> 'type', 'id', r.value ->> 'id', 'reason', 'invoiced') as entry
    from jsonb_array_elements(v_refs) r
    where r.value ->> 'type' in ('order', 'shipment') and not exists (
      select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'sourceId' = lower(r.value ->> 'id')
        and ((e.value ->> 'qty')::numeric > 0 or e.value ->> 'reason' is not null))
    union all
    select jsonb_build_object('type', e.value ->> 'sourceType', 'id', e.value ->> 'sourceId', 'reason', e.value ->> 'reason', 'quantity', e.value ->> 'avail')
    from jsonb_array_elements(v_cand) e where e.value ->> 'reason' is not null
  ) x;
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
$$;

revoke execute
  on function "better_supabase"."invoice_from_sources"(uuid, jsonb, jsonb, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."invoice_from_sources"(uuid, jsonb, jsonb, jsonb)
  to authenticated, service_role;

-- The sources an organization can invoice now: delivered order lines and
-- shipments with quantity left, and unbilled time, each with the amount before
-- tax. party is { type, id } and keeps the orders whose buyer matches it and the
-- time on that subject; without it every source is listed.
create or replace function "better_supabase"."sources_ready_to_invoice" (
  tenant uuid,
  party  jsonb default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', sources_ready_to_invoice.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('type', g."sourceType", 'id', g."sourceId", 'reference', g.ref, 'currency', g.currency,
      'lines', g.lines, 'quantity', g.quantity::text, 'amount', g.amount::text) order by g."sourceType", g.ref, g."sourceId")
    from (select c."sourceType", c."sourceId", min(c.ref) as ref, min(c.currency) as currency, count(*) as lines, sum(c.qty) as quantity,
        sum(round(c.qty * c."unitAmount") - c."discountAmount")::bigint as amount
      from (
  with so as materialized (
    select o."id" as id from "better_supabase"."orders" o
    where o."tenant_id" = sources_ready_to_invoice.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected" and (sources_ready_to_invoice.party is null or (o."buyer" @> sources_ready_to_invoice.party))
  ), sp as materialized (
    select sh."id" as source_id, coalesce(sh."reference", sh."id"::text) as ref, sl."id" as source_line, so.id as order_id,
      sl."variant_id"::text as item, sl."quantity"::numeric as quantity,
      greatest(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0)::numeric, 0) as left_over,
      al.order_line as order_line
    from so
    join "better_supabase"."shipments" sh on sh."tenant_id" = sources_ready_to_invoice.tenant and sh."subject_id" = so.id::text and sh."subject_type" = 'order' and sh."status" = 'delivered'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    left join lateral (select case when al."line_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then al."line_id"::uuid end as order_line from "better_supabase"."stock_allocations" al
      where al."id" = sl."allocation_id" and al."tenant_id" = sources_ready_to_invoice.tenant and al."document_type" = 'order' and al."document_id" = so.id::text) al on true
  ), ln as (
    select l."id" as id, so.id as order_id, coalesce(l."variant_id", l."id")::text as item, l."position" as pos,
      l."quantity"::numeric as ordered, l."quantity_returned"::numeric as returned,
      (case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end)::numeric as fulfilled,
      coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done,
      coalesce((select sum(sp.quantity) from sp where sp.order_line = l."id"), 0) as shipped,
      greatest(coalesce((select sum(al."fulfilled" - coalesce((select sum(xl."quantity") from "better_supabase"."shipment_lines" xl join "better_supabase"."shipments" xs on xs."id" = xl."shipment_id"
        where xl."allocation_id" = al."id" and xl."direction" = 'outbound' and xs."status" not in ('draft', 'cancelled')), 0))
        from "better_supabase"."stock_allocations" al where al."tenant_id" = sources_ready_to_invoice.tenant and al."document_type" = 'order' and al."document_id" = so.id::text and al."line_id" = l."id"::text), 0), 0)::numeric as other_stock
    from so join "better_supabase"."order_lines" l on l."order_id" = so.id
  ), base as (
    select ln.*, least(ln.ordered, greatest(ln.fulfilled, ln.shipped + least(ln.fulfilled, ln.other_stock))) as sure,
      coalesce((select sum(sp.quantity) from sp where sp.order_id = ln.order_id and sp.item = ln.item), 0) as item_shipped
    from ln
  ), item as (
    select base.*, sum(base.ordered) over w as item_ordered, sum(base.fulfilled) over w as item_fulfilled, sum(base.sure) over w as item_sure,
      sum(base.returned + base.done) over w as item_gone,
      coalesce(sum(base.ordered - base.sure) over (w order by base.pos, base.id rows between unbounded preceding and 1 preceding), 0) as room_before
    from base window w as (partition by base.order_id, base.item)
  ), op as materialized (
    -- Units no order line is known for go to the lines of the variant in order.
    select item.*, v.units, item.item_shipped > item.item_ordered as over,
      greatest(item.sure + greatest(least(item.ordered - item.sure, v.units - item.item_sure - item.room_before), 0) - item.returned - item.done, 0) as line_open,
      greatest(v.units - item.item_gone, 0) as item_open,
      case when item.item_shipped > item.item_ordered then item.item_shipped - item.item_ordered
        else least(item.item_ordered, item.item_fulfilled + item.item_shipped) - v.units end as gap
    from item cross join lateral (select greatest(item.item_sure, least(item.item_ordered, item.item_shipped)) as units) v
  ), known as (
    select op.order_id::text as part, 1 as rank, 'order'::text as source_type, op.order_id as source_id, op.id as source_line, null::text as ref, op.order_id, op.item, op.id as order_line,
      op.line_open, op.item_open, null::numeric as requested, least(op.line_open, op.item_open) as avail
    from op
    where true
    union all
    select sp.source_id::text, 2, 'shipment', sp.source_id, sp.source_line, sp.ref, sp.order_id, op.item, op.id, op.line_open, op.item_open, null, sp.left_over
    from sp join op on op.id = sp.order_line where true
  ), by_line as (
    select known.*, w.want, coalesce(sum(w.want) over (partition by known.part, known.order_line
      order by known.rank, known.source_id, known.source_line rows between unbounded preceding and 1 preceding), 0) as before
    from known cross join lateral (select least(coalesce(known.requested, known.avail), known.avail) as want) w
  ), by_item as (
    select by_line.*, g.granted, coalesce(sum(g.granted) over (partition by by_line.part, by_line.order_id, by_line.item
      order by by_line.rank, by_line.source_id, by_line.source_line rows between unbounded preceding and 1 preceding), 0) as item_before
    from by_line cross join lateral (select greatest(least(by_line.want, by_line.line_open - by_line.before), 0) as granted) g
  ), first as materialized (
    select by_item.*, greatest(least(by_item.granted, by_item.item_open - by_item.item_before), 0) as qty from by_item
  ), loose as (
    select sp.source_id::text as part, sp.source_id, sp.source_line, sp.ref, sp.order_id, sp.item, sp.left_over,
      coalesce(sum(sp.left_over) over (partition by sp.source_id, sp.order_id, sp.item order by sp.source_id, sp.source_line rows between unbounded preceding and 1 preceding), 0) as lo
    from sp where not exists (select 1 from op where op.id = sp.order_line)
  ), room as (
    select p.part, op.order_id, op.item, op.id, op.pos, r.open,
      coalesce(sum(r.open) over (partition by p.part, op.order_id, op.item order by op.pos, op.id rows between unbounded preceding and 1 preceding), 0) as lo,
      op.item_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_id = op.order_id and first.item = op.item), 0) as item_left
    from (select distinct loose.part, loose.order_id, loose.item from loose) p
    join op on op.order_id = p.order_id and op.item = p.item
    cross join lateral (select op.line_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_line = op.id), 0) as open) r
  ), taken as materialized (
    select first.part, first.rank, first.source_type, first.source_id, first.source_line, first.ref, first.order_line, first.requested, first.avail, first.qty
    from first where first.qty > 0 or first.requested is not null
    union all
    select loose.part, 3, 'shipment', loose.source_id, loose.source_line, loose.ref, room.id, null, loose.left_over, q.qty
    from loose join room on room.part = loose.part and room.order_id = loose.order_id and room.item = loose.item
    cross join lateral (select least(loose.lo + loose.left_over, room.lo + room.open, room.item_left) - greatest(loose.lo, room.lo) as qty) q
    where q.qty > 0
  ), billable as (
    select taken.*, coalesce(sum(taken.qty) over (partition by taken.part, taken.order_line
      order by taken.rank, taken.source_id, taken.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from taken
  )
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    v.ref, l."position" as pos, l."title" || ' (' || v.ref || ')' as description, r.qty, r.avail, r.requested,
    l."unit_amount" as "unitAmount",
    (round(l."discount"::numeric * (op.done + r.earlier + r.qty) / op.ordered) - round(l."discount"::numeric * (op.done + r.earlier) / op.ordered))::bigint as "discountAmount",
    case when v.net > 0 then round(l."tax" * 10000.0 / v.net)::integer else 0 end as "taxRateBps",
    l."tax_code_id" as "taxCodeId", l."variant_id" as variant,
    l."billing_party" as "billingParty", l."billing_party_id" as "billingPartyId",
    l."billing_account_id" as "billingAccountId", l."unit_cost" as "unitCost",
    o."currency"::text as currency, o."tax_inclusive" as "taxInclusive", o."buyer" as buyer, null::text as reason
  from billable r
  join op on op.id = r.order_line
  join "better_supabase"."order_lines" l on l."id" = op.id
  join "better_supabase"."orders" o on o."id" = op.order_id
  cross join lateral (select coalesce(r.ref, o."number"::text) as ref, case when o."tax_inclusive" then l."total" - l."tax" else l."total" end as net) v) c where c.qty > 0
      group by c."sourceType", c."sourceId") g), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('type', 'time', 'id', null, 'reference', x.value ->> 'description', 'currency', x.value ->> 'currency',
        'lines', 1, 'quantity', x.value ->> 'quantity', 'amount', round((x.value ->> 'quantity')::numeric * (x.value ->> 'unitAmount')::numeric)::bigint::text,
        'entryIds', x.value -> 'entryIds') order by x.ordinality)
      from jsonb_array_elements("better_supabase"."time_lines_for_invoice"(sources_ready_to_invoice.tenant, case when sources_ready_to_invoice.party is null then null else jsonb_build_object('subject', sources_ready_to_invoice.party) end, 'subject')) with ordinality x(value, ordinality)), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."sources_ready_to_invoice"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."sources_ready_to_invoice"(uuid, jsonb)
  to authenticated, service_role;

-- The draft invoice of one order: the delivered, unreturned quantity of its
-- lines that no live invoice has yet, through invoice_from_sources, with the
-- order's buyer as the party, else attrs.party ({ type, id }), else the company
-- or contact of the quote it came from. attrs: party, lines ([{ id, quantity }], a part of it), title and the keys of
-- create_invoice. An order whose quote was invoiced is refused. Needs the
-- invoices create and the orders read permission.
create or replace function "better_supabase"."invoice_from_order" (
  order_id uuid,
  attrs    jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
$$;

revoke execute on function "better_supabase"."invoice_from_order"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."invoice_from_order"(uuid, jsonb)
  to authenticated, service_role;

-- A draft invoice for a part of an active contract's value. attrs.amount
-- (minor units as text) is what this invoice bills, before tax, and what is
-- left without it; description and taxRateBps shape the line, and the rest
-- goes to create_invoice. A contract is never billed for more than its value
-- per term, and a voided invoice hands its amount back. A contract without a
-- value has no cap and needs an amount. Needs the invoices create and the
-- contracts read permission.
create or replace function "better_supabase"."invoice_from_contract" (
  contract uuid,
  attrs    jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
$$;

revoke execute on function "better_supabase"."invoice_from_contract"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."invoice_from_contract"(uuid, jsonb)
  to authenticated, service_role;

-- The draft purchase bill of a purchase order: what it received and no live
-- bill has yet, at the order's unit costs, or the quantities in attrs.lines
-- ([{ id, quantity }], never more than that). Bills that name the order but
-- were entered by hand count by product. attrs takes supplierReference,
-- termsDays and the other keys of create_invoice. Needs the invoices purchase
-- and the inventory read permission.
create or replace function "better_supabase"."invoice_from_purchase_order" (
  purchase_order uuid,
  attrs          jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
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
  -- A line can be listed more than once; what counts is its sum.
  if exists (select 1 from jsonb_array_elements(coalesce(v_wanted, '[]'::jsonb)) w
    group by w ->> 'id' having sum((w ->> 'quantity')::numeric) > coalesce((v_open ->> (w ->> 'id'))::numeric, 0)) then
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
$$;

revoke execute
  on function "better_supabase"."invoice_from_purchase_order"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."invoice_from_purchase_order"(uuid, jsonb)
  to authenticated, service_role;

-- The shared body of the invoice and credit_note import targets (ADR 0141).
-- item.data is { number, issuedOn, dueOn?, status?, title?, currency, termsDays?, note?,
-- company?, contact?, origin?, direction?, supplierReference?, legalEntityId?,
-- buyer?, createdAt?,
-- pricesIncludeTax?, attrs?, lines, taxLines?, totals?, payments? }; a credit
-- note adds originalId or original (the identifier of the credited invoice).
-- The document is created and issued with its number as is, takes the stored
-- tax and totals, then its payments with their original dates. A document that
-- is already imported is kept as it is: the item reports a warning.
create or replace function "better_supabase"."import_invoice_document" (
  item       jsonb,
  subject_id text,
  v_credit   boolean
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := (import_invoice_document.item ->> 'tenant')::uuid;
  v_data jsonb := import_invoice_document.item -> 'data';
  v_status text := case when v_credit then 'issued' else coalesce(v_data ->> 'status', 'issued') end;
  v_number text := nullif(btrim(v_data ->> 'number'), '');
  v_issued_on date;
  v_due_on date;
  v_original uuid;
  v_made jsonb;
  v_id uuid;
  v_row "better_supabase"."invoices";
  v_warnings jsonb := '[]'::jsonb;
  v_computed jsonb;
  v_given jsonb;
  v_pay jsonb;
  v_index integer := 0;
begin
  if import_invoice_document.subject_id is not null then
    select * into v_row from "better_supabase"."invoices" x where x."id" = import_invoice_document.subject_id::uuid and x."tenant_id" = v_tenant;
    if not found then
      raise exception 'the invoice no longer exists' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    if coalesce(v_data ->> 'update', 'keep') is distinct from 'apply' then
      return jsonb_build_object('subjectId', v_row."id"::text, 'updatedAt', v_row."updated_at", 'warnings', jsonb_build_array(jsonb_build_object('code', 'IMPORT_DOCUMENT_CHANGED', 'message', 'the source document changed after it was imported; an imported document is kept as imported, so void or credit it and import the correction as a new document')));
    end if;
    v_id := v_row."id";
    update "better_supabase"."invoices" x set
      "status" = case when v_row."status"::text in ('void', 'paid') and coalesce((v_data ->> 'repost')::boolean, false) = false then v_row."status" else coalesce(nullif(v_data ->> 'status', ''), v_row."status"::text) end,
      "title" = coalesce(nullif(v_data ->> 'title', ''), x."title"),
      "currency" = coalesce(nullif(v_data ->> 'currency', ''), x."currency"),
      "terms_days" = coalesce((v_data ->> 'termsDays')::integer, x."terms_days"),
      "issued_on" = coalesce(nullif(v_data ->> 'issuedOn', '')::date, x."issued_on"),
      "due_on" = coalesce(nullif(v_data ->> 'dueOn', '')::date, x."due_on"),
      "company_id" = coalesce(nullif(v_data ->> 'companyId', ''), x."company_id"),
      "supplier_reference" = coalesce(nullif(btrim(coalesce(v_data ->> 'supplierReference', v_data -> 'attrs' ->> 'supplierReference')), ''), x."supplier_reference"),
      "subtotal" = coalesce((v_data -> 'totals' ->> 'subtotal')::bigint, x."subtotal"),
      "tax_total" = coalesce((v_data -> 'totals' ->> 'tax')::bigint, x."tax_total"),
      "total" = coalesce((v_data -> 'totals' ->> 'total')::bigint, x."total")
    where x."id" = v_id;
    if coalesce((v_data ->> 'repost')::boolean, false) or v_row."status"::text not in ('void', 'paid') then
      if (select count(*) from "better_supabase"."invoice_lines" l where l."parent_id" = v_id) = jsonb_array_length(coalesce(v_data -> 'lines', '[]'::jsonb)) then
        update "better_supabase"."invoice_lines" l set
          "description" = coalesce(nullif(e.l ->> 'title', ''), nullif(e.l ->> 'description', ''), l."description"),
          "tax_rate_bps" = coalesce((e.l ->> 'taxRateBps')::integer, l."tax_rate_bps"),
          "tax_code" = coalesce(nullif(e.l ->> 'taxCode', ''), l."tax_code")
        from jsonb_array_elements(v_data -> 'lines') with ordinality as e(l, n)
        where l."parent_id" = v_id and l."position" = e.n::integer;
      elsif jsonb_typeof(v_data -> 'lines') = 'array' then
        perform "better_supabase"."set_invoice_lines"(v_id, v_data -> 'lines');
      end if;
    end if;
    select * into v_row from "better_supabase"."invoices" x where x."id" = v_id;
    return jsonb_build_object('subjectId', v_id::text, 'updatedAt', v_row."updated_at", 'warnings', v_warnings);
  end if;
  if not v_credit and coalesce((v_data -> 'totals' ->> 'total')::bigint, 0) < 0 then
    if coalesce(nullif(v_data ->> 'originalId', ''), nullif(import_invoice_document.item -> 'resolved' ->> 'original', '')) is not null then
      v_credit := true;
    else
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_CREDIT_WITHOUT_ORIGINAL', 'message', 'a negative total has no original invoice, so it stays an invoice'));
    end if;
  end if;

  if v_status not in ('draft', 'issued', 'partially_paid', 'paid', 'void', 'uncollectible') then
    raise exception 'status is draft, issued, partially_paid, paid, void or uncollectible' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(v_data -> 'lines') is distinct from 'array' or jsonb_array_length(v_data -> 'lines') = 0 then
    raise exception 'a document needs at least one line' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_status <> 'draft' and v_number is null then
    raise exception 'an issued document needs its number' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_issued_on := coalesce(nullif(v_data ->> 'issuedOn', '')::date, nullif(v_data ->> 'suppliedOn', '')::date);
    v_due_on := nullif(v_data ->> 'dueOn', '')::date;
  exception when others then
    raise exception 'issuedOn and dueOn are dates' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_status <> 'draft' and v_issued_on is null then
    raise exception 'an issued document needs its issue date' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  if coalesce(v_data ->> 'onTaken', 'fail') not in ('fail', 'next_free') then
    raise exception 'onTaken is fail or next_free' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_data ->> 'onTaken' = 'next_free' and v_number is not null and exists (select 1 from "better_supabase"."invoices" x where x."tenant_id" = v_tenant and x."identifier" = v_number) then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || v_number || ' was taken; the next free number was issued'));
    v_number := null;
  end if;

  if v_credit then
    v_original := coalesce(
      nullif(v_data ->> 'originalId', '')::uuid,
      nullif(import_invoice_document.item -> 'resolved' ->> 'original', '')::uuid,
      (select x."id" from "better_supabase"."invoices" x where x."tenant_id" = v_tenant and x."identifier" = v_data ->> 'original' limit 1)
    );
    if v_original is null and coalesce(v_data ->> 'settlement', 'payments') = 'row' then
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_CREDIT_WITHOUT_ORIGINAL', 'message', 'a credit note has no original invoice, so no posting was made'));
      v_credit := false;
    elsif v_original is null then
      raise exception 'a credit note names the invoice it credits (originalId or original)' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
  end if;
  if v_credit then
    v_made := "better_supabase"."credit_invoice"(v_original, v_data -> 'lines', nullif(v_data ->> 'note', ''), v_number, v_issued_on);
    v_id := (v_made ->> 'id')::uuid;
  else
    v_made := "better_supabase"."create_invoice"(v_tenant, coalesce(v_data -> 'attrs', '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
      'title', coalesce(nullif(v_data ->> 'title', ''), replace('Invoice {number}', '{number}', coalesce(v_number, 'draft'))),
      'currency', v_data -> 'currency',
      'termsDays', v_data -> 'termsDays',
      'note', v_data -> 'note',
      'company', v_data -> 'company',
      'contact', v_data -> 'contact',
      'origin', v_data -> 'origin',
      'direction', v_data -> 'direction',
      'supplierReference', v_data -> 'supplierReference',
      'pricesIncludeTax', v_data -> 'pricesIncludeTax',
      'discountBps', v_data -> 'discountBps',
      'discountAmount', v_data -> 'discountAmount')), v_data -> 'lines');
    v_id := (v_made ->> 'id')::uuid;
  end if;
  update "better_supabase"."invoices" x set legal_entity_id = case when v_credit then x.legal_entity_id else nullif(v_data ->> 'legalEntityId', '')::uuid end,
    "buyer" = case when jsonb_typeof(v_data -> 'buyer') = 'object' then v_data -> 'buyer' else x."buyer" end,
    "created_at" = coalesce(nullif(v_data ->> 'createdAt', '')::timestamptz, x."created_at")
  where x."id" = v_id;
  update "better_supabase"."invoices" x set "supplied_on" = coalesce(nullif(v_data ->> 'suppliedOn', '')::date, v_issued_on)
  where x."id" = v_id;
  update "better_supabase"."invoice_lines" l set "product_type" = 'product'
  where l."parent_id" = v_id and l."product_id" is not null and l."product_type" is distinct from 'product';
  if v_status <> 'draft' and not v_credit then
    perform "better_supabase"."issue_invoice"(v_id, v_issued_on, v_due_on, null, v_number);
  end if;
  if jsonb_typeof(v_data -> 'taxLines') = 'array' then
    v_computed := coalesce((
      select jsonb_object_agg(k.key, jsonb_build_object('net', k.net, 'tax', k.tax))
      from (select coalesce(y."tax_code", '') || ':' || y."tax_rate_bps"::text as key, sum(y."net") as net, sum(y."tax") as tax
        from "better_supabase"."invoice_tax_lines" y where y."invoice_id" = v_id group by 1) k
    ), '{}'::jsonb);
    v_given := coalesce((
      select jsonb_object_agg(k.key, jsonb_build_object('net', k.net, 'tax', k.tax))
      from (select coalesce(g.value ->> 'taxCode', '') || ':' || coalesce((g.value ->> 'taxRateBps')::integer, 0)::text as key,
          sum((g.value ->> 'net')::bigint) as net, sum((g.value ->> 'tax')::bigint) as tax
        from jsonb_array_elements(v_data -> 'taxLines') g group by 1) k
    ), '{}'::jsonb);
    if v_computed <> v_given then
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_TAX_MISMATCH', 'message', 'the stored tax per code differs from the tax computed from the lines; the stored amounts were kept', 'computed', v_computed, 'given', v_given));
    end if;
    delete from "better_supabase"."invoice_tax_lines" y where y."invoice_id" = v_id;
    insert into "better_supabase"."invoice_tax_lines" ("tenant_id", "invoice_id", "tax_rate_bps", "tax_code", "tax_code_id", "net", "tax", "gross", "discount", "show_tax")
    select v_tenant, v_id, coalesce((g.value ->> 'taxRateBps')::integer, 0), nullif(g.value ->> 'taxCode', ''), nullif(g.value ->> 'taxCodeId', '')::uuid,
      (g.value ->> 'net')::bigint, (g.value ->> 'tax')::bigint,
      coalesce((g.value ->> 'gross')::bigint, (g.value ->> 'net')::bigint + (g.value ->> 'tax')::bigint),
      coalesce((g.value ->> 'discount')::bigint, 0), coalesce((g.value ->> 'showTax')::boolean, true)
    from jsonb_array_elements(v_data -> 'taxLines') g;
  end if;
  if jsonb_typeof(v_data -> 'totals') = 'object' then
    select * into v_row from "better_supabase"."invoices" x where x."id" = v_id;
    if (v_data -> 'totals' ->> 'subtotal' is not null and (v_data -> 'totals' ->> 'subtotal')::bigint <> v_row."subtotal")
      or (v_data -> 'totals' ->> 'tax' is not null and (v_data -> 'totals' ->> 'tax')::bigint <> v_row."tax_total")
      or (v_data -> 'totals' ->> 'total' is not null and (v_data -> 'totals' ->> 'total')::bigint <> v_row."total") then
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_TOTALS_MISMATCH', 'message', 'the stored totals differ from the totals computed from the lines; the stored totals were kept',
        'computed', jsonb_build_object('subtotal', v_row."subtotal"::text, 'tax', v_row."tax_total"::text, 'total', v_row."total"::text),
        'given', v_data -> 'totals'));
    end if;
    update "better_supabase"."invoices" x set
      "subtotal" = coalesce((v_data -> 'totals' ->> 'subtotal')::bigint, x."subtotal"),
      "tax_total" = coalesce((v_data -> 'totals' ->> 'tax')::bigint, x."tax_total"),
      "total" = coalesce((v_data -> 'totals' ->> 'total')::bigint, x."total")
    where x."id" = v_id;
  end if;
  if coalesce(v_data ->> 'settlement', 'payments') = 'row' then
    update "better_supabase"."invoices" x set
      "paid_total" = coalesce((v_data -> 'settlement' ->> 'paidCents')::bigint, x."paid_total"),
      "paid_at" = coalesce((v_data -> 'settlement' ->> 'paidOn')::timestamptz, x."paid_at"),
      "status" = case v_data -> 'settlement' ->> 'state'
        when 'paid' then 'paid'
        when 'partially_paid' then 'partially_paid'
        when 'open' then 'issued'
        else x."status"
      end
    where x."id" = v_id;
  elsif jsonb_typeof(v_data -> 'payments') = 'array' and jsonb_array_length(v_data -> 'payments') > 0 then
    if v_credit or v_status = 'draft' then
      raise exception 'only an issued invoice takes payments' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    select * into v_row from "better_supabase"."invoices" x where x."id" = v_id;
    for v_pay in select p.value from jsonb_array_elements(v_data -> 'payments') p loop
      v_index := v_index + 1;
      perform "better_supabase"."record_invoice_payment"(
        v_id, (v_pay ->> 'amount')::bigint, upper(coalesce(v_pay ->> 'currency', v_row."currency")),
        (v_pay ->> 'paidAt')::timestamptz, coalesce(nullif(v_pay ->> 'method', ''), 'import'),
        coalesce(nullif(v_pay ->> 'reference', ''), import_invoice_document.item ->> 'key' || ':payment:' || v_index::text),
        nullif(v_pay ->> 'note', ''), null, null);
    end loop;
    update "better_supabase"."invoices" x set "paid_at" = (select max((p.value ->> 'paidAt')::timestamptz) from jsonb_array_elements(v_data -> 'payments') p)
    where x."id" = v_id and x."paid_at" is not null and jsonb_typeof(v_data -> 'payments') = 'array';
  end if;
  if nullif(v_data ->> 'paymentTermCode', '') is not null then
    update "better_supabase"."invoices" x set "payment_terms_id" = (
      select z."id" from "better_supabase"."payment_terms" z
      where z."tenant_id" = v_tenant and z."code" = v_data ->> 'paymentTermCode'
      limit 1
    )
    where x."id" = v_id;
  end if;
  update "better_supabase"."invoice_lines" l set "tax_code" = (
    select min(c."code") from "better_supabase"."tax_codes" c
    join "better_supabase"."tax_rates" r on r."tax_code_id" = c."id"
    where c."tenant_id" = v_tenant and r."rate_bps" = l."tax_rate_bps"
    having count(distinct c."id") = 1
  )
  where l."parent_id" = v_id and l."tax_code" is null;
  if exists (
    select 1 from "better_supabase"."invoice_lines" l
    where l."parent_id" = v_id and l."tax_code" is null and l."tax_rate_bps" is not null
      and (
        select count(distinct c."id") from "better_supabase"."tax_codes" c
        join "better_supabase"."tax_rates" r on r."tax_code_id" = c."id"
        where c."tenant_id" = v_tenant and r."rate_bps" = l."tax_rate_bps"
      ) > 1
  ) then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_TAX_CODE_AMBIGUOUS', 'message', 'a tax rate matches more than one tax code'));
  end if;
  if v_status = 'void' then
    perform "better_supabase"."void_invoice"(v_id, coalesce(nullif(v_data ->> 'voidReason', ''), 'imported as void'));
  elsif v_status = 'uncollectible' then
    perform "better_supabase"."write_off_invoice"(v_id, nullif(v_data ->> 'writeOffReason', ''));
  end if;
  select * into v_row from "better_supabase"."invoices" x where x."id" = v_id;
  if v_status in ('partially_paid', 'paid') and v_row."status"::text <> v_status then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_STATUS_MISMATCH', 'message', 'the payments give the status ' || v_row."status"::text || ', not ' || v_status, 'status', v_row."status"::text));
  end if;
  return jsonb_build_object('subjectId', v_id::text, 'updatedAt', v_row."updated_at", 'warnings', v_warnings);
end;
$$;

revoke execute
  on function "better_supabase"."import_invoice_document"(jsonb, text, boolean)
  from public, anon, authenticated;

create or replace function "better_supabase"."import_invoice" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security definer
  set search_path = ''
  as $$
  select "better_supabase"."import_invoice_document"(import_invoice.item, import_invoice.subject_id, false)
$$;

revoke execute
  on function "better_supabase"."import_invoice"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."import_invoice"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."import_credit_note" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security definer
  set search_path = ''
  as $$
  select "better_supabase"."import_invoice_document"(import_credit_note.item, import_credit_note.subject_id, true)
$$;

revoke execute
  on function "better_supabase"."import_credit_note"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."import_credit_note"(uuid, jsonb, text) to service_role;

-- The open_item import target: an opening open-item list. item.data is
-- { number, issuedOn, dueOn?, currency, balance, side? (customer or supplier),
-- title?, company?, contact?, legalEntityId? } for one open invoice or bill; it
-- imports as an issued document of one line for the open balance with its
-- original number and dates, so ageing and allocation work on it. Importing the
-- same row again writes nothing.
create or replace function "better_supabase"."import_open_item" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_data jsonb := import_open_item.item -> 'data';
  v_balance bigint;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or coalesce(v_data ->> 'balance', '') !~ '^[0-9]{1,18}$' or (v_data ->> 'balance')::bigint = 0 then
    raise exception 'an open item has a positive integer balance in minor units' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if coalesce(v_data ->> 'side', 'customer') not in ('customer', 'supplier') then
    raise exception 'side is customer or supplier' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  v_balance := (v_data ->> 'balance')::bigint;
  return "better_supabase"."import_invoice_document"(jsonb_set(import_open_item.item, '{data}', jsonb_strip_nulls(jsonb_build_object(
    'number', v_data -> 'number', 'status', 'issued', 'issuedOn', v_data -> 'issuedOn', 'dueOn', v_data -> 'dueOn',
    'currency', v_data -> 'currency', 'company', v_data -> 'company', 'contact', v_data -> 'contact',
    'legalEntityId', v_data -> 'legalEntityId',
    'direction', case when v_data ->> 'side' = 'supplier' then 'purchase' else 'sales' end,
    'title', coalesce(nullif(v_data ->> 'title', ''), replace('Opening balance {number}', '{number}', coalesce(v_data ->> 'number', ''))),
    'lines', jsonb_build_array(jsonb_build_object('description', replace('Opening balance {number}', '{number}', coalesce(v_data ->> 'number', '')),
      'quantity', 1, 'unitAmount', v_balance, 'taxRateBps', 0)),
    'totals', jsonb_build_object('subtotal', v_balance, 'tax', 0, 'total', v_balance)))),
    import_open_item.subject_id, false);
end;
$$;

revoke execute
  on function "better_supabase"."import_open_item"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."import_open_item"(uuid, jsonb, text) to service_role;

-- When an invoice last changed, for the conflict check of imports.
create or replace function "better_supabase"."invoice_updated_at" (
  subject_id text
)
  returns timestamptz
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select x."updated_at" from "better_supabase"."invoices" x where x."id" = $1::uuid
$$;

revoke execute
  on function "better_supabase"."invoice_updated_at"(text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."invoice_updated_at"(text) to service_role;

-- Totals and cost of one record's lines per billing party (ADR 0141). It runs
-- as the caller, so only lines the caller can read count.
create or replace function "better_supabase"."document_totals_by_billing_party" (
  document uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(g.row order by g.party, g.party_id, g.account_id), '[]'::jsonb)
  from (
    select l."billing_party" as party, l."billing_party_id" as party_id, l."billing_account_id"::text as account_id,
      jsonb_build_object(
        'billingParty', l."billing_party", 'billingPartyId', l."billing_party_id", 'billingAccountId', l."billing_account_id"::text,
        'lines', count(*), 'net', sum((round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))))::text, 'cost', sum(round(l."quantity" * l."unit_cost"))::text
      ) as row
    from "better_supabase"."invoice_lines" l
    where l."parent_id" = document and true
    group by 1, 2, 3
  ) g
$$;

revoke execute
  on function "better_supabase"."document_totals_by_billing_party"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."document_totals_by_billing_party"(uuid)
  to authenticated, service_role;

-- The entry of an issued invoice or credit note for accounting: the receivable
-- against revenue and tax per rate, mirrored for a credit note. A purchase bill
-- credits the supplier's payable against expense (one line per set of line
-- dimensions) and deductible tax.
create or replace function "better_supabase"."accounting_invoice_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with inv as (
    select x."id" as id, x."tenant_id" as tenant, x."issued_on" as issued_on, x."currency" as currency,
      x."identifier" as identifier, x."title" as title, x."subtotal" as subtotal, x."tax_total" as tax_total,
      x."total" as total, x."company_id"::text as party,
      case when x."kind" = 'credit_note' then -1 else 1 end as sign,
      x."direction" = 'purchase' as purchase, nullif(x."dimensions", '{}'::jsonb) as dimensions,
      x."purchase_order_id" is not null as ordered
    from "better_supabase"."invoices" x
    where x."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."invoices")."id") and x."status" not in ('draft', 'void')
  ),
  counted as (
    select (g.value ->> 'rate')::integer as rate, g.value ->> 'code' as code, (g.value ->> 'net')::bigint as net, (g.value ->> 'tax')::bigint as tax
    from inv cross join lateral jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(inv.id) -> 'groups') g
  ),
  rates as (
    select g.rate, g.code,
      case when sum(g.net) over () = inv.subtotal then g.net else case when coalesce(sum(g.net) over (), 0) = 0
        then case when row_number() over w = count(*) over () then inv.subtotal else 0 end
        else round(inv.subtotal * sum(g.net) over w / sum(g.net) over ()) - round(inv.subtotal * (sum(g.net) over w - g.net) / sum(g.net) over ())
      end end as net,
      case when sum(g.tax) over () = inv.tax_total then g.tax else case when coalesce(sum(g.tax) over (), 0) = 0
        then case when row_number() over w = count(*) over () then inv.tax_total else 0 end
        else round(inv.tax_total * sum(g.tax) over w / sum(g.tax) over ()) - round(inv.tax_total * (sum(g.tax) over w - g.tax) / sum(g.tax) over ())
      end end as tax
    from counted g cross join inv
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ),
  parts as (
    select l."tax_rate_bps" as rate, l."tax_code"::text as code, (inv.purchase and inv.ordered and l."product_id" is not null) as clearing, case when inv.purchase then coalesce(l."dimensions", '{}'::jsonb) else '{}'::jsonb end as dim, sum(round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))) as net
    from "better_supabase"."invoice_lines" l cross join inv
    where l."parent_id" = inv.id and inv.purchase and true
    group by 1, 2, 3, 4
  ),
  shares as (
    select r.rate, r.code, coalesce(p.clearing, false) as clearing, coalesce(p.dim, '{}'::jsonb) as dim,
      case when coalesce(sum(p.net) over (partition by r.rate, r.code), 0) = 0
        then case when row_number() over w = count(*) over (partition by r.rate, r.code) then r.net else 0 end
        else round(r.net * sum(p.net) over w / sum(p.net) over (partition by r.rate, r.code)) - round(r.net * (sum(p.net) over w - p.net) / sum(p.net) over (partition by r.rate, r.code))
      end as net
    from rates r left join parts p on p.rate = r.rate and p.code is not distinct from r.code
    window w as (partition by r.rate, r.code order by p.clearing, p.dim::text rows between unbounded preceding and current row)
  )
  select jsonb_build_object(
    'organizationId', inv.tenant,
    'entryDate', inv.issued_on,
    'currency', inv.currency,
    'reference', inv.identifier,
    'memo', inv.title,
    'lines', case when inv.purchase then jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'payable', 'credit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', case when s.clearing then 'payable' else 'expense' end, 'debit', (inv.sign * s.net)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'dimensions', case when not s.clearing then nullif(coalesce(inv.dimensions, '{}'::jsonb) || s.dim, '{}'::jsonb) end))) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'tax_receivable', 'debit', (inv.sign * s.tax)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from rates s where s.tax <> 0), '[]'::jsonb) else jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'debit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'revenue', 'credit', (inv.sign * s.net)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'tax_payable', 'credit', (inv.sign * s.tax)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from rates s where s.tax <> 0), '[]'::jsonb) end
  ) || case when inv.purchase then jsonb_build_object('journal', 'purchase') else '{}'::jsonb end
  from inv
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_lines"(text)
  from public, anon, authenticated;

-- The entry of an invoice payment for accounting: bank against the receivable,
-- the other way round for a refund. Paying a purchase bill debits the payable
-- and credits bank.
create or replace function "better_supabase"."accounting_invoice_payment_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', coalesce(y."metadata" ->> 'reference', inv."identifier"),
    'memo', 'Payment of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_payment', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', case when inv."direction" = 'purchase' then 'credit' else 'debit' end, p.amount::text),
      jsonb_strip_nulls(jsonb_build_object('role', case when inv."direction" = 'purchase' then 'payable' else 'receivable' end, case when inv."direction" = 'purchase' then 'debit' else 'credit' end, p.amount::text, 'partyId', inv."company_id"::text, 'settles', jsonb_build_object('sourceType', 'invoice', 'sourceId', inv."id"::text))))
  )
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id" = (y."metadata" ->> 'invoiceId')::uuid
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" = case when inv."direction" = 'purchase' then 'invoices:paid:' || inv."currency" else 'invoices:cash:' || inv."currency" end
  ) p
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices' and p.amount <> 0
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_payment_lines"(text)
  from public, anon, authenticated;

-- The entry of an invoice charge for accounting: the receivable against
-- revenue, with no tax.
create or replace function "better_supabase"."accounting_invoice_charge_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'entryDate', (c."created_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', inv."identifier",
    'memo', 'Charge on ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_charge', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'debit', c."amount"::text, 'partyId', inv."company_id"::text)),
      jsonb_strip_nulls(jsonb_build_object('role', 'revenue', 'credit', c."amount"::text, 'description', c."description")))
  )
  from "better_supabase"."invoice_charges" c
  join "better_supabase"."invoices" inv on inv."id" = c."invoice_id"
  where c."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."invoice_charges")."id") and c."amount" <> 0 and not (inv."direction" = 'purchase')
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_charge_lines"(text)
  from public, anon, authenticated;

-- The entry of an early payment discount for accounting: the receivable against
-- revenue for a sale, the payable against expense for a bill.
create or replace function "better_supabase"."accounting_invoice_discount_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', y."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', inv."identifier",
    'memo', 'Early payment discount on ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_discount', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', case when inv."direction" = 'purchase' then jsonb_build_array(
        jsonb_strip_nulls(jsonb_build_object('role', 'payable', 'debit', d.amount::text, 'partyId', inv."company_id"::text)),
        jsonb_build_object('role', 'expense', 'credit', d.amount::text, 'description', 'Early payment discount'))
      else jsonb_build_array(
        jsonb_build_object('role', 'revenue', 'postingAccount', 'sales_discount', 'debit', d.amount::text, 'description', 'Early payment discount'),
        jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'credit', d.amount::text, 'partyId', inv."company_id"::text))) end
  )
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id"::text = y."metadata" ->> 'invoiceId'
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" like 'invoices:discount:%'
  ) d
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices'
    and y."kind" = 'invoice.discount' and d.amount > 0
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_discount_lines"(text)
  from public, anon, authenticated;

-- The entry of a written-off invoice for accounting: the open balance against
-- expenses, the receivable cleared.
create or replace function "better_supabase"."accounting_invoice_write_off_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'currency', inv."currency",
    'reference', inv."identifier",
    'memo', 'Write-off of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_write_off', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'expense', 'debit', b.balance::text),
      jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'credit', b.balance::text, 'partyId', inv."company_id"::text)))
  )
  from "better_supabase"."invoices" inv
  cross join lateral (select inv."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = inv."id"), 0) - inv."credited_total" - inv."paid_total" as balance) b
  where inv."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."invoices")."id") and b.balance > 0 and not (inv."direction" = 'purchase')
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_write_off_lines"(text)
  from public, anon, authenticated;

-- The entry of a party payment's unallocated rest for accounting: bank against
-- the party's receivable.
create or replace function "better_supabase"."accounting_invoice_party_payment_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', y."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', y."metadata" ->> 'currency',
    'reference', y."metadata" ->> 'reference',
    'memo', 'Payment on account', 'memoKey', 'accounting.invoice_party_payment', 'memoParams', '{}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', 'debit', p.amount::text),
      jsonb_build_object('role', 'receivable', 'credit', p.amount::text, 'partyId', y."metadata" ->> 'partyId'))
  )
  from "better_supabase"."ledger_transactions" y
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" = 'invoices:cash:' || (y."metadata" ->> 'currency')
  ) p
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices'
    and y."metadata" ? 'partyId' and not y."metadata" ? 'invoiceId' and p.amount <> 0
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_party_payment_lines"(text)
  from public, anon, authenticated;

-- The entry of party credit applied to an invoice for accounting: the party's
-- receivable that holds the credit against the invoice's receivable. An
-- overpayment released to credit books the same lines under its own memo.
create or replace function "better_supabase"."accounting_invoice_credit_application_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', inv."identifier",
    'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'receivable', 'debit', abs(p.amount)::text, 'partyId', y."metadata" ->> 'partyId'),
      jsonb_build_object('role', 'receivable', 'credit', abs(p.amount)::text, 'partyId', y."metadata" ->> 'partyId'))
  ) || case when p.amount < 0
    then jsonb_build_object('memo', 'Overpayment released from ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_credit_release')
    else jsonb_build_object('memo', 'Credit applied to ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_credit_application')
  end
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id"::text = y."metadata" ->> 'invoiceId'
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" = 'invoices:credit:' || (y."metadata" ->> 'partyId') || ':' || inv."currency"
  ) p
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices'
    and y."metadata" ->> 'method' = 'credit' and y."metadata" ? 'partyId' and y."reverses" is null and p.amount <> 0
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_credit_application_lines"(text)
  from public, anon, authenticated;

-- The entry of a reversed invoice payment for accounting: the entry of the
-- payment it reverses with debit and credit swapped, linked to it.
create or replace function "better_supabase"."accounting_invoice_payment_reversal_lines" (
  source_id text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select (o.doc - 'lines') || jsonb_build_object(
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'memo', 'Reversal of payment of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_payment_reversal', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'reverses', jsonb_build_object('sourceType', s.source_type, 'sourceId', y."reverses"::text),
    'lines', (select jsonb_agg((l.value - 'debit' - 'credit') || jsonb_strip_nulls(jsonb_build_object('debit', l.value -> 'credit', 'credit', l.value -> 'debit'))
      order by l.ordinality) from jsonb_array_elements(o.doc -> 'lines') with ordinality l))
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id" = (y."metadata" ->> 'invoiceId')::uuid
  cross join lateral (select case when y."metadata" ->> 'method' = 'credit' then 'invoice_credit_application' else 'invoice_payment' end as source_type) s
  cross join lateral (select case s.source_type when 'invoice_credit_application' then "better_supabase"."accounting_invoice_credit_application_lines"(y."reverses"::text)
      else "better_supabase"."accounting_invoice_payment_lines"(y."reverses"::text) end as doc) o
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices'
    and y."reverses" is not null and o.doc is not null
$$;

revoke execute
  on function "better_supabase"."accounting_invoice_payment_reversal_lines"(text)
  from public, anon, authenticated;

-- The invoice status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_invoice_status"()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>issued' then 'issue' when 'issued>partially_paid' then 'part_pay' when 'uncollectible>partially_paid' then 'part_pay' when 'issued>paid' then 'pay' when 'partially_paid>paid' then 'pay' when 'uncollectible>paid' then 'pay' when 'partially_paid>issued' then 'reopen' when 'paid>issued' then 'reopen' when 'paid>partially_paid' then 'part_reopen' when 'draft>void' then 'void' when 'issued>void' then 'void' when 'issued>uncollectible' then 'write_off' when 'partially_paid>uncollectible' then 'write_off' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('void', 'write_off') or (v_move is null and v_to in ('void', 'uncollectible')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the invoice can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('issue', 'void', 'write_off') then coalesce(better_supabase.can('tenant', new."tenant_id", 'invoices.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."guard_invoice_status"()
  from public, anon, authenticated;

create trigger "bsb_invoice_status_guard"
  after update on "better_supabase"."invoices"
  for each row
  when (old."status" is distinct from new."status")
  execute function "better_supabase"."guard_invoice_status"();

create trigger "bsb_invoice_status_insert_guard"
  after insert on "better_supabase"."invoices"
  for each row
  when (new."status"::text in ('void', 'uncollectible'))
  execute function "better_supabase"."guard_invoice_status"();

-- Records each invoice status change. An import records none.
create or replace function "better_supabase"."record_invoice_status"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('invoice.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'invoice', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>issued' then 'issue' when 'issued>partially_paid' then 'part_pay' when 'uncollectible>partially_paid' then 'part_pay' when 'issued>paid' then 'pay' when 'partially_paid>paid' then 'pay' when 'uncollectible>paid' then 'pay' when 'partially_paid>issued' then 'reopen' when 'paid>issued' then 'reopen' when 'paid>partially_paid' then 'part_reopen' when 'draft>void' then 'void' when 'issued>void' then 'void' when 'issued>uncollectible' then 'write_off' when 'partially_paid>uncollectible' then 'write_off' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'invoices/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/invoices');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'invoice', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."record_invoice_status"()
  from public, anon, authenticated;

create trigger "bsb_invoice_status_record"
  after update on "better_supabase"."invoices"
  for each row
  when (old."status" is distinct from new."status")
  execute function "better_supabase"."record_invoice_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."invoices"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or
      (("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read')))) or
      (("tenant_id")::text, ('invoice')::text, ("id"::text)::text) in
      (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or (("tenant_id")::text, ("company_type")::text, ("company_id"::text)::text) in
      (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g) or
      (("tenant_id")::text, ("contact_type")::text, ("contact_id"::text)::text) in
      (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoices"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoices"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoices"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_lines"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."invoices" x where x."id" = "parent_id"))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_lines"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_lines"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_lines"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_charges"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."invoices" x where x."id" = "invoice_id"))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_charges"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_charges"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_charges"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_dunning_levels"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_dunning_levels"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_dunning_levels"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_dunning_levels"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_dunning_runs"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_dunning_runs"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_dunning_runs"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_dunning_runs"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_dunning_run_items"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_dunning_run_items"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_dunning_run_items"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_dunning_run_items"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_dunning_history"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_dunning_history"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_dunning_history"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_dunning_history"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_allocations"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_allocations"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_allocations"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_allocations"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_open_items"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_open_items"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_open_items"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_open_items"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."invoice_line_sources"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."invoice_line_sources"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."invoice_line_sources"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."invoice_line_sources"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."e_invoice_endpoints"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."e_invoice_endpoints"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."e_invoice_endpoints"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."e_invoice_endpoints"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."e_invoice_deliveries"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."e_invoice_deliveries"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."e_invoice_deliveries"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."e_invoice_deliveries"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "invoice_lines_tenant_idx" on "better_supabase"."invoice_lines" ("tenant_id");

create index "invoice_charges_tenant_idx" on "better_supabase"."invoice_charges" ("tenant_id");

create index "invoice_dunning_run_items_tenant_idx"
  on "better_supabase"."invoice_dunning_run_items" ("tenant_id");

create index "invoice_dunning_history_tenant_idx"
  on "better_supabase"."invoice_dunning_history" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."invoice_dunning_levels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."e_invoice_endpoints"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."e_invoice_deliveries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What invoices declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_invoices"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"invoices","level":4,"operations":{"read":"invoices.read","write":"invoices.write","manage":"invoices.manage","purchase":"invoices.purchase","overrideMatch":"invoices.override_match","collect":"invoices.collect","approve":"invoices.approve","send":"invoices.send"},"tables":[
  {"name":"better_supabase.invoices","table":"\"better_supabase\".\"invoices\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_lines","table":"\"better_supabase\".\"invoice_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_charges","table":"\"better_supabase\".\"invoice_charges\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_levels","table":"\"better_supabase\".\"invoice_dunning_levels\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_runs","table":"\"better_supabase\".\"invoice_dunning_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_run_items","table":"\"better_supabase\".\"invoice_dunning_run_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_history","table":"\"better_supabase\".\"invoice_dunning_history\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_allocations","table":"\"better_supabase\".\"invoice_allocations\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_open_items","table":"\"better_supabase\".\"invoice_open_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_line_sources","table":"\"better_supabase\".\"invoice_line_sources\"","tenant":"tenant_id"},
  {"name":"better_supabase.e_invoice_endpoints","table":"\"better_supabase\".\"e_invoice_endpoints\"","tenant":"tenant_id"},
  {"name":"better_supabase.e_invoice_deliveries","table":"\"better_supabase\".\"e_invoice_deliveries\"","tenant":"tenant_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_invoices"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_invoices"() to service_role;

create trigger "bsb_search_invoice_index"
  after insert or delete on "better_supabase"."invoices"
  for each row
  execute function "better_supabase"."search_index_row"('invoice', 'id');

create trigger "bsb_search_invoice_index_u"
  after update of "id", "tenant_id", "title" on "better_supabase"."invoices"
  for each row
  when
    (old."id" is distinct from new."id" or old."tenant_id" is distinct from new."tenant_id" or
    old."title" is distinct from new."title")
  execute function "better_supabase"."search_index_row"('invoice', 'id');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.invoices deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"invoice","event_prefix":"invoice","archive_column":"archived_at"}');

-- blocks.invoices.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_invoice" (
  tenant uuid,
  attrs  jsonb,
  lines  jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_invoice"($1, $2, $3) $$;

revoke execute on function "api"."create_invoice"(uuid, jsonb, jsonb) from public, anon;

grant execute on function "api"."create_invoice"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."update_invoice" (
  invoice uuid,
  attrs   jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."update_invoice"($1, $2) $$;

revoke execute on function "api"."update_invoice"(uuid, jsonb) from public, anon;

grant execute on function "api"."update_invoice"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_invoice" (
  invoice uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_invoice"($1) $$;

revoke execute on function "api"."delete_invoice"(uuid) from public, anon;

grant execute on function "api"."delete_invoice"(uuid) to authenticated, service_role;

create or replace function "api"."archive_invoice" (
  invoice uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."archive_invoice"($1) $$;

revoke execute on function "api"."archive_invoice"(uuid) from public, anon;

grant execute on function "api"."archive_invoice"(uuid) to authenticated, service_role;

create or replace function "api"."restore_invoice" (
  invoice uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."restore_invoice"($1) $$;

revoke execute on function "api"."restore_invoice"(uuid) from public, anon;

grant execute on function "api"."restore_invoice"(uuid) to authenticated, service_role;

create or replace function "api"."set_invoice_lines" (
  parent uuid,
  lines  jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_invoice_lines"($1, $2) $$;

revoke execute on function "api"."set_invoice_lines"(uuid, jsonb) from public, anon;

grant execute on function "api"."set_invoice_lines"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."issue_invoice" (
  invoice      uuid,
  issued_on    date,
  due_on       date  default null,
  actor        jsonb default null,
  fixed_number text  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."issue_invoice"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."issue_invoice"(uuid, date, date, jsonb, text) from public, anon;

grant execute
  on function "api"."issue_invoice"(uuid, date, date, jsonb, text)
  to authenticated, service_role;

create or replace function "api"."record_invoice_payment" (
  invoice   uuid,
  amount    bigint,
  currency  text,
  paid_at   timestamptz,
  method    text,
  reference text,
  note      text        default null,
  actor     jsonb       default null,
  reason    text        default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_invoice_payment"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;

revoke execute
  on function
    "api"."record_invoice_payment"(uuid, bigint, text, timestamptz, text, text, text, jsonb, text)
  from public, anon;

grant execute
  on function
    "api"."record_invoice_payment"(uuid, bigint, text, timestamptz, text, text, text, jsonb, text)
  to authenticated, service_role;

create or replace function "api"."list_invoice_payments" (
  invoice uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_payments"($1) $$;

revoke execute on function "api"."list_invoice_payments"(uuid) from public, anon;

grant execute on function "api"."list_invoice_payments"(uuid) to authenticated, service_role;

create or replace function "api"."page_invoices" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_invoices"($1, $2) $$;

revoke execute on function "api"."page_invoices"(uuid, jsonb) from public, anon;

grant execute on function "api"."page_invoices"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_invoice" (
  invoice_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_invoice"($1) $$;

revoke execute on function "api"."get_invoice"(uuid) from public, anon;

grant execute on function "api"."get_invoice"(uuid) to authenticated, service_role;

create or replace function "api"."list_invoices_for_subject" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  page_size    integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoices_for_subject"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."list_invoices_for_subject"(uuid, text, text, integer)
  from public, anon;

grant execute
  on function "api"."list_invoices_for_subject"(uuid, text, text, integer)
  to authenticated, service_role;

create or replace function "api"."credit_invoice" (
  invoice      uuid,
  lines        jsonb,
  note         text,
  fixed_number text  default null,
  issued_on    date  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."credit_invoice"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."credit_invoice"(uuid, jsonb, text, text, date) from public, anon;

grant execute
  on function "api"."credit_invoice"(uuid, jsonb, text, text, date)
  to authenticated, service_role;

create or replace function "api"."void_invoice" (
  invoice uuid,
  reason  text,
  actor   jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."void_invoice"($1, $2, $3) $$;

revoke execute on function "api"."void_invoice"(uuid, text, jsonb) from public, anon;

grant execute on function "api"."void_invoice"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."write_off_invoice" (
  invoice uuid,
  reason  text  default null,
  actor   jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."write_off_invoice"($1, $2, $3) $$;

revoke execute on function "api"."write_off_invoice"(uuid, text, jsonb) from public, anon;

grant execute
  on function "api"."write_off_invoice"(uuid, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."reverse_invoice_payment" (
  payment uuid,
  reason  text  default null,
  actor   jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."reverse_invoice_payment"($1, $2, $3) $$;

revoke execute on function "api"."reverse_invoice_payment"(uuid, text, jsonb) from public, anon;

grant execute
  on function "api"."reverse_invoice_payment"(uuid, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."recompute_invoice_status" (
  invoice uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."recompute_invoice_status"($1) $$;

revoke execute on function "api"."recompute_invoice_status"(uuid) from public, anon;

grant execute on function "api"."recompute_invoice_status"(uuid) to authenticated, service_role;

create or replace function "api"."create_invoice_charge" (
  invoice     uuid,
  amount      bigint,
  currency    text,
  description text,
  actor       jsonb  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_invoice_charge"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."create_invoice_charge"(uuid, bigint, text, text, jsonb)
  from public, anon;

grant execute
  on function "api"."create_invoice_charge"(uuid, bigint, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."delete_invoice_charge" (
  charge uuid,
  actor  jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_invoice_charge"($1, $2) $$;

revoke execute on function "api"."delete_invoice_charge"(uuid, jsonb) from public, anon;

grant execute on function "api"."delete_invoice_charge"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invoice_aging" (
  tenant    uuid,
  currency  text,
  as_of     date,
  direction text default 'sales'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_aging"($1, $2, $3, $4) $$;

revoke execute on function "api"."invoice_aging"(uuid, text, date, text) from public, anon;

grant execute
  on function "api"."invoice_aging"(uuid, text, date, text)
  to authenticated, service_role;

create or replace function "api"."invoice_from_quote" (
  quote               uuid,
  deposit_bps         integer,
  deposit_amount      bigint  default null,
  deposit_description text    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_from_quote"($1, $2, $3, $4) $$;

revoke execute on function "api"."invoice_from_quote"(uuid, integer, bigint, text) from public, anon;

grant execute
  on function "api"."invoice_from_quote"(uuid, integer, bigint, text)
  to authenticated, service_role;

create or replace function "api"."purchase_bill_match" (
  invoice uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."purchase_bill_match"($1) $$;

revoke execute on function "api"."purchase_bill_match"(uuid) from public, anon;

grant execute on function "api"."purchase_bill_match"(uuid) to authenticated, service_role;

create or replace function "api"."list_party_credits" (
  tenant   uuid,
  party_id text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_party_credits"($1, $2) $$;

revoke execute on function "api"."list_party_credits"(uuid, text) from public, anon;

grant execute on function "api"."list_party_credits"(uuid, text) to authenticated, service_role;

create or replace function "api"."record_party_payment" (
  tenant      uuid,
  party_id    text,
  amount      bigint,
  currency    text,
  allocations jsonb,
  received_on date,
  reference   text,
  method      text   default null,
  note        text   default null,
  actor       jsonb  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_party_payment"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) $$;

revoke execute
  on function
    "api"."record_party_payment"(uuid, text, bigint, text, jsonb, date, text, text, text, jsonb)
  from public, anon;

grant execute
  on function
    "api"."record_party_payment"(uuid, text, bigint, text, jsonb, date, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."apply_party_credit" (
  party_id text,
  invoice  uuid,
  amount   bigint,
  actor    jsonb  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."apply_party_credit"($1, $2, $3, $4) $$;

revoke execute on function "api"."apply_party_credit"(text, uuid, bigint, jsonb) from public, anon;

grant execute
  on function "api"."apply_party_credit"(text, uuid, bigint, jsonb)
  to authenticated, service_role;

create or replace function "api"."release_invoice_overpayment" (
  invoice   uuid,
  reference text,
  amount    bigint default null,
  actor     jsonb  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."release_invoice_overpayment"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."release_invoice_overpayment"(uuid, text, bigint, jsonb)
  from public, anon;

grant execute
  on function "api"."release_invoice_overpayment"(uuid, text, bigint, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_invoice_dunning_levels" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_dunning_levels"($1) $$;

revoke execute on function "api"."list_invoice_dunning_levels"(uuid) from public, anon;

grant execute on function "api"."list_invoice_dunning_levels"(uuid) to authenticated, service_role;

create or replace function "api"."set_invoice_dunning_levels" (
  tenant uuid,
  levels jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_invoice_dunning_levels"($1, $2) $$;

revoke execute on function "api"."set_invoice_dunning_levels"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."set_invoice_dunning_levels"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."run_invoice_dunning" (
  tenant uuid default null,
  as_of  date default null
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."run_invoice_dunning"($1, $2) $$;

revoke execute on function "api"."run_invoice_dunning"(uuid, date) from public, anon, authenticated;

grant execute on function "api"."run_invoice_dunning"(uuid, date) to service_role;

create or replace function "api"."pause_invoice_dunning" (
  invoice uuid,
  until   date,
  reason  text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."pause_invoice_dunning"($1, $2, $3) $$;

revoke execute on function "api"."pause_invoice_dunning"(uuid, date, text) from public, anon;

grant execute
  on function "api"."pause_invoice_dunning"(uuid, date, text)
  to authenticated, service_role;

create or replace function "api"."list_invoice_dunning_runs" (
  tenant uuid,
  max    integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_dunning_runs"($1, $2) $$;

revoke execute on function "api"."list_invoice_dunning_runs"(uuid, integer) from public, anon;

grant execute
  on function "api"."list_invoice_dunning_runs"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."list_invoice_dunning_run_items" (
  run uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_dunning_run_items"($1) $$;

revoke execute on function "api"."list_invoice_dunning_run_items"(uuid) from public, anon;

grant execute
  on function "api"."list_invoice_dunning_run_items"(uuid)
  to authenticated, service_role;

create or replace function "api"."list_invoice_dunning_history" (
  invoice uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_dunning_history"($1) $$;

revoke execute on function "api"."list_invoice_dunning_history"(uuid) from public, anon;

grant execute on function "api"."list_invoice_dunning_history"(uuid) to authenticated, service_role;

create or replace function "api"."hand_over_to_collection" (
  invoice_ids     uuid[],
  agency_party_id text,
  note            text   default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."hand_over_to_collection"($1, $2, $3) $$;

revoke execute on function "api"."hand_over_to_collection"(uuid[], text, text) from public, anon;

grant execute
  on function "api"."hand_over_to_collection"(uuid[], text, text)
  to authenticated, service_role;

create or replace function "api"."set_invoice_e_endpoint" (
  tenant      uuid,
  party_kind  text,
  party_id    text,
  scheme      text default null,
  endpoint_id text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_invoice_e_endpoint"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."set_invoice_e_endpoint"(uuid, text, text, text, text)
  from public, anon;

grant execute
  on function "api"."set_invoice_e_endpoint"(uuid, text, text, text, text)
  to authenticated, service_role;

create or replace function "api"."e_invoice_endpoints" (
  invoice uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."e_invoice_endpoints"($1) $$;

revoke execute on function "api"."e_invoice_endpoints"(uuid) from public, anon;

grant execute on function "api"."e_invoice_endpoints"(uuid) to authenticated, service_role;

create or replace function "api"."find_e_endpoint_party" (
  tenant      uuid,
  scheme      text,
  endpoint_id text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."find_e_endpoint_party"($1, $2, $3) $$;

revoke execute on function "api"."find_e_endpoint_party"(uuid, text, text) from public, anon;

grant execute
  on function "api"."find_e_endpoint_party"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."record_e_invoice_delivery" (
  tenant        uuid,
  direction     text,
  channel       text,
  message_id    text default null,
  format        text default null,
  state         text default null,
  invoice       uuid default null,
  reason        text default null,
  document_hash text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_e_invoice_delivery"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;

revoke execute
  on function
    "api"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text)
  from public, anon;

grant execute
  on function
    "api"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."set_e_invoice_delivery_state" (
  delivery   uuid,
  state      text,
  reason     text default null,
  invoice    uuid default null,
  message_id text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_e_invoice_delivery_state"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text)
  from public, anon;

grant execute
  on function "api"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text)
  to authenticated, service_role;

create or replace function "api"."record_e_invoice_response" (
  delivery      uuid,
  response_code text,
  reason        text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_e_invoice_response"($1, $2, $3) $$;

revoke execute on function "api"."record_e_invoice_response"(uuid, text, text) from public, anon;

grant execute
  on function "api"."record_e_invoice_response"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."reserve_e_invoice_response" (
  delivery       uuid,
  response_code  text,
  replace_unsent boolean default false
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."reserve_e_invoice_response"($1, $2, $3) $$;

revoke execute on function "api"."reserve_e_invoice_response"(uuid, text, boolean) from public, anon;

grant execute
  on function "api"."reserve_e_invoice_response"(uuid, text, boolean)
  to authenticated, service_role;

create or replace function "api"."release_e_invoice_response" (
  delivery    uuid,
  response_id uuid
)
  returns void
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."release_e_invoice_response"($1, $2) $$;

revoke execute on function "api"."release_e_invoice_response"(uuid, uuid) from public, anon;

grant execute
  on function "api"."release_e_invoice_response"(uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."accept_e_invoice" (
  delivery  uuid,
  issued_on date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accept_e_invoice"($1, $2) $$;

revoke execute on function "api"."accept_e_invoice"(uuid, date) from public, anon;

grant execute on function "api"."accept_e_invoice"(uuid, date) to authenticated, service_role;

create or replace function "api"."find_e_invoice_delivery" (
  channel    text,
  message_id text,
  tenant     uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."find_e_invoice_delivery"($1, $2, $3) $$;

revoke execute on function "api"."find_e_invoice_delivery"(text, text, uuid) from public, anon;

grant execute
  on function "api"."find_e_invoice_delivery"(text, text, uuid)
  to authenticated, service_role;

create or replace function "api"."set_e_invoice_registration" (
  tenant       uuid,
  party_kind   text,
  party_id     text,
  channel      text,
  registration text,
  reason       text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_e_invoice_registration"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."set_e_invoice_registration"(uuid, text, text, text, text, text)
  from public, anon;

grant execute
  on function "api"."set_e_invoice_registration"(uuid, text, text, text, text, text)
  to authenticated, service_role;

create or replace function "api"."list_e_invoice_registrations" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_e_invoice_registrations"($1) $$;

revoke execute on function "api"."list_e_invoice_registrations"(uuid) from public, anon;

grant execute on function "api"."list_e_invoice_registrations"(uuid) to authenticated, service_role;

create or replace function "api"."list_e_invoice_deliveries" (
  tenant    uuid,
  direction text default null,
  state     text default null,
  invoice   uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_e_invoice_deliveries"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."list_e_invoice_deliveries"(uuid, text, text, uuid)
  from public, anon;

grant execute
  on function "api"."list_e_invoice_deliveries"(uuid, text, text, uuid)
  to authenticated, service_role;

create or replace function "api"."rebuild_open_items" (
  tenant uuid
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."rebuild_open_items"($1) $$;

revoke execute on function "api"."rebuild_open_items"(uuid) from public, anon, authenticated;

grant execute on function "api"."rebuild_open_items"(uuid) to service_role;

create or replace function "api"."open_items_drift" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_items_drift"($1) $$;

revoke execute on function "api"."open_items_drift"(uuid) from public, anon;

grant execute on function "api"."open_items_drift"(uuid) to authenticated, service_role;

create or replace function "api"."open_items_page" (
  tenant    uuid,
  side      text    default null,
  party_id  text    default null,
  "limit"   integer default 50,
  after     jsonb   default null,
  count_cap integer default 10000
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_items_page"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."open_items_page"(uuid, text, text, integer, jsonb, integer)
  from public, anon;

grant execute
  on function "api"."open_items_page"(uuid, text, text, integer, jsonb, integer)
  to authenticated, service_role;

create or replace function "api"."open_items_for_party" (
  tenant   uuid,
  party_id text default null,
  as_of    date default null,
  side     text default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_items_for_party"($1, $2, $3, $4) $$;

revoke execute on function "api"."open_items_for_party"(uuid, text, date, text) from public, anon;

grant execute
  on function "api"."open_items_for_party"(uuid, text, date, text)
  to authenticated, service_role;

create or replace function "api"."open_item_ageing" (
  tenant uuid,
  side   text default null,
  as_of  date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_item_ageing"($1, $2, $3) $$;

revoke execute on function "api"."open_item_ageing"(uuid, text, date) from public, anon;

grant execute on function "api"."open_item_ageing"(uuid, text, date) to authenticated, service_role;

create or replace function "api"."list_invoice_allocations" (
  tenant     uuid,
  reference  text default null,
  invoice_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_invoice_allocations"($1, $2, $3) $$;

revoke execute on function "api"."list_invoice_allocations"(uuid, text, uuid) from public, anon;

grant execute
  on function "api"."list_invoice_allocations"(uuid, text, uuid)
  to authenticated, service_role;

create or replace function "api"."allocate_payment" (
  tenant      uuid,
  payment     jsonb,
  allocations jsonb,
  actor       jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."allocate_payment"($1, $2, $3, $4) $$;

revoke execute on function "api"."allocate_payment"(uuid, jsonb, jsonb, jsonb) from public, anon;

grant execute
  on function "api"."allocate_payment"(uuid, jsonb, jsonb, jsonb)
  to authenticated, service_role;

create or replace function "api"."unallocate_payment" (
  tenant    uuid,
  reference text,
  actor     jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."unallocate_payment"($1, $2, $3) $$;

revoke execute on function "api"."unallocate_payment"(uuid, text, jsonb) from public, anon;

grant execute
  on function "api"."unallocate_payment"(uuid, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."allocate_existing" (
  tenant       uuid,
  invoice      uuid,
  reference    text,
  amount       bigint,
  party        text,
  allocated_on date   default current_date,
  ledger_entry uuid   default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."allocate_existing"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute
  on function "api"."allocate_existing"(uuid, uuid, text, bigint, text, date, uuid)
  from public, anon;

grant execute
  on function "api"."allocate_existing"(uuid, uuid, text, bigint, text, date, uuid)
  to authenticated, service_role;

create or replace function "api"."import_allocation" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_allocation"($1, $2, $3) $$;

revoke execute
  on function "api"."import_allocation"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_allocation"(uuid, jsonb, text) to service_role;

create or replace function "api"."recompute_invoice_totals" (
  tenant      uuid,
  invoice_ids uuid[]  default null,
  dry_run     boolean default true
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."recompute_invoice_totals"($1, $2, $3) $$;

revoke execute on function "api"."recompute_invoice_totals"(uuid, uuid[], boolean) from public, anon;

grant execute
  on function "api"."recompute_invoice_totals"(uuid, uuid[], boolean)
  to authenticated, service_role;

create or replace function "api"."clone_invoice" (
  source    uuid,
  overrides jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."clone_invoice"($1, $2) $$;

revoke execute on function "api"."clone_invoice"(uuid, jsonb) from public, anon;

grant execute on function "api"."clone_invoice"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invoice_task_materials" (
  invoice  uuid,
  task     uuid,
  line_ids uuid[] default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_task_materials"($1, $2, $3) $$;

revoke execute on function "api"."invoice_task_materials"(uuid, uuid, uuid[]) from public, anon;

grant execute
  on function "api"."invoice_task_materials"(uuid, uuid, uuid[])
  to authenticated, service_role;

create or replace function "api"."invoice_from_sources" (
  tenant      uuid,
  party       jsonb,
  source_refs jsonb,
  options     jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_from_sources"($1, $2, $3, $4) $$;

revoke execute on function "api"."invoice_from_sources"(uuid, jsonb, jsonb, jsonb) from public, anon;

grant execute
  on function "api"."invoice_from_sources"(uuid, jsonb, jsonb, jsonb)
  to authenticated, service_role;

create or replace function "api"."sources_ready_to_invoice" (
  tenant uuid,
  party  jsonb default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."sources_ready_to_invoice"($1, $2) $$;

revoke execute on function "api"."sources_ready_to_invoice"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."sources_ready_to_invoice"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."invoice_from_order" (
  order_id uuid,
  attrs    jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_from_order"($1, $2) $$;

revoke execute on function "api"."invoice_from_order"(uuid, jsonb) from public, anon;

grant execute on function "api"."invoice_from_order"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invoice_from_contract" (
  contract uuid,
  attrs    jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_from_contract"($1, $2) $$;

revoke execute on function "api"."invoice_from_contract"(uuid, jsonb) from public, anon;

grant execute on function "api"."invoice_from_contract"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invoice_from_purchase_order" (
  purchase_order uuid,
  attrs          jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_from_purchase_order"($1, $2) $$;

revoke execute on function "api"."invoice_from_purchase_order"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."invoice_from_purchase_order"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."import_invoice" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_invoice"($1, $2, $3) $$;

revoke execute
  on function "api"."import_invoice"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_invoice"(uuid, jsonb, text) to service_role;

create or replace function "api"."import_credit_note" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_credit_note"($1, $2, $3) $$;

revoke execute
  on function "api"."import_credit_note"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_credit_note"(uuid, jsonb, text) to service_role;

create or replace function "api"."import_open_item" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_open_item"($1, $2, $3) $$;

revoke execute
  on function "api"."import_open_item"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_open_item"(uuid, jsonb, text) to service_role;

create or replace function "api"."invoice_updated_at" (
  subject_id text
)
  returns timestamptz
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."invoice_updated_at"($1) $$;

revoke execute on function "api"."invoice_updated_at"(text) from public, anon, authenticated;

grant execute on function "api"."invoice_updated_at"(text) to service_role;

create or replace function "api"."document_totals_by_billing_party" (
  document uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."document_totals_by_billing_party"($1) $$;

revoke execute on function "api"."document_totals_by_billing_party"(uuid) from public, anon;

grant execute
  on function "api"."document_totals_by_billing_party"(uuid)
  to authenticated, service_role;
