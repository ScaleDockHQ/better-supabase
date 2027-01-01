-- better-supabase module: promotions
-- @bsb-block promotions@3 managed
-- @bsb-hash sha256:ee0cc8a3df555ff3ba33e00d8c885ddce049a263f3c615b4dd826acf5b1d253f
-- Percentage, fixed and free-shipping promotions, automatic or by code, with usage limits and stacking rules, priced into orders carts.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Promotions (percentage, fixed or free shipping), automatic or by code,
-- with usage limits and stacking rules; orders prices carts with them.

create table "better_supabase"."promotions" (
  "id"                 uuid        primary key default gen_random_uuid(),
  "tenant_id"          uuid        not null,
  "name"               text        not null constraint bsb_promotions_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "description"        text        constraint bsb_promotions_description_check
    check (length("description") <= 2000),
  "kind"               text        not null constraint bsb_promotions_kind_check
    check ("kind" in ('percentage', 'fixed', 'free_shipping')),
  "discount_bps"       integer     constraint bsb_promotions_discount_bps_check
    check ("discount_bps" > 0 and "discount_bps" <= 10000),
  "currency"           char(3)     constraint bsb_promotions_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "amount"             bigint      constraint bsb_promotions_amount_check check ("amount" > 0),
  "min_subtotal"       bigint      constraint bsb_promotions_min_subtotal_check
    check ("min_subtotal" > 0),
  "scope"              text        not null default 'order' constraint bsb_promotions_scope_check
    check ("scope" in ('order', 'products', 'categories', 'collections')),
  "target_ids"         uuid[]      not null default '{}',
  "starts_at"          timestamptz,
  "ends_at"            timestamptz,
  "usage_limit"        integer     constraint bsb_promotions_usage_limit_check
    check ("usage_limit" > 0),
  "per_customer_limit" integer     constraint bsb_promotions_per_customer_limit_check
    check ("per_customer_limit" > 0),
  "redemptions"        integer     not null default 0 constraint bsb_promotions_redemptions_check
    check ("redemptions" >= 0),
  "stackable"          boolean     not null default false,
  "priority"           integer     not null default 0,
  "automatic"          boolean     not null default false,
  "active"             boolean     not null default true,
  "created_at"         timestamptz not null default now(),
  "updated_at"         timestamptz not null default now(),
  constraint bsb_promotions_check check (("kind" = 'percentage') = ("discount_bps" is not null)),
  constraint bsb_promotions_check1 check (("kind" = 'fixed') = ("amount" is not null)),
  constraint bsb_promotions_check2
    check (("amount" is null and "min_subtotal" is null) or "currency" is not null),
  constraint bsb_promotions_check3
    check ("ends_at" is null or "starts_at" is null or "ends_at" > "starts_at")
);

create index promotions_tenant_idx
  on "better_supabase"."promotions" ("tenant_id", "active", "automatic");

alter table "better_supabase"."promotions"
  enable row level security;

revoke all on "better_supabase"."promotions" from public, anon, authenticated;

grant select on "better_supabase"."promotions" to authenticated;

grant all on "better_supabase"."promotions" to service_role;

create policy bsb_promotions_read on "better_supabase"."promotions"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))));

create table "better_supabase"."promotion_codes" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "promotion_id" uuid        not null references "better_supabase"."promotions" ("id")
    on delete cascade,
  "code"         text        not null constraint bsb_promotion_codes_code_check
    check ("code" ~ '^[A-Z0-9_-]{3,40}$'),
  "usage_limit"  integer     constraint bsb_promotion_codes_usage_limit_check
    check ("usage_limit" > 0),
  "redemptions"  integer     not null default 0 constraint bsb_promotion_codes_redemptions_check
    check ("redemptions" >= 0),
  "created_at"   timestamptz not null default now(),
  unique ("tenant_id", "code")
);

create index promotion_codes_promotion_idx on "better_supabase"."promotion_codes" ("promotion_id");

alter table "better_supabase"."promotion_codes"
  enable row level security;

revoke all on "better_supabase"."promotion_codes" from public, anon, authenticated;

grant select on "better_supabase"."promotion_codes" to authenticated;

grant all on "better_supabase"."promotion_codes" to service_role;

create policy bsb_promotion_codes_read on "better_supabase"."promotion_codes"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))));

create table "better_supabase"."cart_promotion_codes" (
  "tenant_id"  uuid        not null,
  "cart_id"    uuid        not null references "better_supabase"."carts" ("id") on delete cascade,
  "code_id"    uuid        not null references "better_supabase"."promotion_codes" ("id")
    on delete cascade,
  "created_at" timestamptz not null default now(),
  primary key ("cart_id", "code_id")
);

create index cart_promotion_codes_code_idx on "better_supabase"."cart_promotion_codes" ("code_id");

alter table "better_supabase"."cart_promotion_codes"
  enable row level security;

revoke all on "better_supabase"."cart_promotion_codes" from public, anon, authenticated;

grant select on "better_supabase"."cart_promotion_codes" to authenticated;

grant all on "better_supabase"."cart_promotion_codes" to service_role;

create policy bsb_cart_promotion_codes_read on "better_supabase"."cart_promotion_codes"
  for select
  to authenticated
  using
    ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))) or exists
    (select 1 from "better_supabase"."carts" x
    where x."id" = "cart_id" and x."user_id" = (select auth.uid())));

create table "better_supabase"."promotion_redemptions" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "promotion_id" uuid        not null references "better_supabase"."promotions" ("id")
    on delete no action,
  "code_id"      uuid        references "better_supabase"."promotion_codes" ("id") on delete
    set null,
  "order_id"     uuid        not null references "better_supabase"."orders" ("id")
    on delete cascade,
  "customer_id"  uuid        references auth.users (id) on delete set null,
  "email"        text,
  "currency"     char(3)     not null constraint bsb_promotion_redemptions_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "amount"       bigint      not null constraint bsb_promotion_redemptions_amount_check
    check ("amount" >= 0),
  "status"       text        not null default 'redeemed'
    constraint bsb_promotion_redemptions_status_check check ("status" in ('redeemed', 'released')),
  "created_at"   timestamptz not null default now(),
  "released_at"  timestamptz,
  unique ("order_id", "promotion_id")
);

create index promotion_redemptions_promotion_idx
  on "better_supabase"."promotion_redemptions" ("promotion_id", "status");

create index promotion_redemptions_customer_idx
  on "better_supabase"."promotion_redemptions" ("customer_id");

create index promotion_redemptions_code_idx on "better_supabase"."promotion_redemptions" ("code_id");

alter table "better_supabase"."promotion_redemptions"
  add constraint "bsb_promotions_redemption_email_lower"
  check ("email" = lower("email"));

alter table "better_supabase"."promotion_redemptions"
  enable row level security;

revoke all on "better_supabase"."promotion_redemptions" from public, anon, authenticated;

grant select on "better_supabase"."promotion_redemptions" to authenticated;

grant all on "better_supabase"."promotion_redemptions" to service_role;

create policy bsb_promotion_redemptions_read on "better_supabase"."promotion_redemptions"
  for select
  to authenticated
  using
    ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))) or
    "customer_id" = (select auth.uid()));

alter table "better_supabase"."promotion_redemptions"
  alter column "order_id" drop not null;

alter table "better_supabase"."promotion_redemptions"
  add column "document_type" text;

alter table "better_supabase"."promotion_redemptions"
  add column "document_id" uuid;

alter table "better_supabase"."promotion_redemptions"
  add constraint "bsb_promotions_redemption_target"
  check (("order_id" is not null and "document_type" is null and "document_id" is null)
    or ("order_id" is null and "document_type" is not null and "document_id" is not null));

create unique index promotion_redemptions_document_key
  on "better_supabase"."promotion_redemptions" ("document_id", "document_type", "promotion_id");

-- Discounts on a whole document (a quote or an invoice): a percentage in
-- basis points or a fixed amount, by hand or from a promotion code. They apply
-- in sequence after the document's own discount, before tax.
create table "better_supabase"."document_discounts" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null constraint bsb_document_discounts_subject_type_check
    check ("subject_type" in ('quote', 'invoice')),
  "subject_id"   uuid        not null,
  "kind"         text        not null constraint bsb_document_discounts_kind_check
    check ("kind" in ('percentage', 'fixed')),
  "discount_bps" integer     constraint bsb_document_discounts_discount_bps_check
    check ("discount_bps" > 0 and "discount_bps" <= 10000),
  "currency"     text        constraint bsb_document_discounts_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "amount"       bigint      constraint bsb_document_discounts_amount_check check ("amount" > 0),
  "label"        text        constraint bsb_document_discounts_label_check
    check (length("label") >= 1 and length("label") <= 200),
  "promotion_id" uuid        references "better_supabase"."promotions" ("id") on delete no action,
  "code_id"      uuid        references "better_supabase"."promotion_codes" ("id") on delete
    set null,
  "sequence"     integer     not null constraint bsb_document_discounts_sequence_check
    check ("sequence" > 0),
  "created_at"   timestamptz not null default now(),
  constraint bsb_document_discounts_check check (("kind" = 'percentage') = ("discount_bps" is
    not null)),
  constraint bsb_document_discounts_check1 check (("kind" = 'fixed') = ("amount" is
    not null and "currency" is not null)),
  unique ("subject_id", "subject_type", "promotion_id")
);

create index document_discounts_tenant_idx
  on "better_supabase"."document_discounts" ("tenant_id", "subject_type");

create index document_discounts_promotion_idx
  on "better_supabase"."document_discounts" ("promotion_id");

create index document_discounts_code_idx on "better_supabase"."document_discounts" ("code_id");

alter table "better_supabase"."document_discounts"
  enable row level security;

revoke all on "better_supabase"."document_discounts" from public, anon, authenticated;

grant select on "better_supabase"."document_discounts" to authenticated;

grant all on "better_supabase"."document_discounts" to service_role;

create policy bsb_document_discounts_read on "better_supabase"."document_discounts"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read')))
  or
    ("subject_type" = 'quote' and "tenant_id" = any(array(select
    better_supabase.tenant_ids_with('quotes.read'))))
  or
    ("subject_type" = 'invoice' and "tenant_id" = any(array(select
    better_supabase.tenant_ids_with('invoices.read')))));

-- Creates or updates a promotion. data holds name, description, kind
-- (percentage, fixed or free_shipping), discountBps (basis points, 10000 is
-- 100 percent), currency, amount and
-- minSubtotal (minor units as text), scope (order, products, categories or
-- collections) with targets, startsAt, endsAt, usageLimit,
-- perCustomerLimit, stackable, priority, automatic and active.

create or replace function "better_supabase"."upsert_promotion" (
  tenant    uuid,
  promotion uuid,
  data      jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := upsert_promotion.tenant;
  v_id uuid := upsert_promotion.promotion;
  v_kind text := data ->> 'kind';
  v_scope text := coalesce(data ->> 'scope', 'order');
  v_currency text := data ->> 'currency';
  v_discount_bps integer;
  v_targets uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_id is not null then
    select x."tenant_id" into v_tenant from "better_supabase"."promotions" x where x."id" = v_id for update;
    if not found or v_tenant is distinct from upsert_promotion.tenant then
      raise exception 'promotion not found' using errcode = 'P0002', hint = 'PROMOTIONS_NOT_FOUND';
    end if;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.manage'), false)) then
    raise exception 'not allowed to manage these promotions' using errcode = '42501', hint = 'PROMOTIONS_FORBIDDEN';
  end if;
  if jsonb_typeof(data) is distinct from 'object' then
    raise exception 'data is an object' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if v_kind is null or v_kind not in ('percentage', 'fixed', 'free_shipping') then
    raise exception 'kind is percentage, fixed or free_shipping' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if v_kind = 'percentage' then
    if coalesce(data ->> 'discountBps', '') !~ '^[0-9]{1,5}$' or (data ->> 'discountBps')::integer <= 0 or (data ->> 'discountBps')::integer > 10000 then
      raise exception 'discountBps is a whole number of basis points above 0 and at most 10000' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
    end if;
    v_discount_bps := (data ->> 'discountBps')::integer;
  end if;
  if v_kind = 'fixed' and ((case when (data ->> 'amount') ~ '^[0-9]{1,18}$' then (data ->> 'amount')::bigint end) is null or (case when (data ->> 'amount') ~ '^[0-9]{1,18}$' then (data ->> 'amount')::bigint end) <= 0) then
    raise exception 'a fixed promotion has an amount above zero' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if data ? 'minSubtotal' and data ->> 'minSubtotal' is not null and ((case when (data ->> 'minSubtotal') ~ '^[0-9]{1,18}$' then (data ->> 'minSubtotal')::bigint end) is null or (case when (data ->> 'minSubtotal') ~ '^[0-9]{1,18}$' then (data ->> 'minSubtotal')::bigint end) <= 0) then
    raise exception 'minSubtotal is an amount above zero' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if (v_kind = 'fixed' or data ->> 'minSubtotal' is not null) and (v_currency is null or "better_supabase"."currency_minor_units"(v_currency) is null) then
    raise exception 'an amount needs an ISO 4217 currency' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if v_scope not in ('order', 'products', 'categories', 'collections') then
    raise exception 'scope is order, products, categories, collections' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if jsonb_typeof(coalesce(data -> 'targets', '[]'::jsonb)) <> 'array' then
    raise exception 'targets is an array of ids' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  select coalesce(array_agg(distinct e::uuid), '{}') into v_targets
  from jsonb_array_elements_text(coalesce(data -> 'targets', '[]'::jsonb)) e;
  if (v_scope = 'order') <> (cardinality(v_targets) = 0) then
    raise exception 'an order promotion has no targets; the other scopes need at least one' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if v_scope <> 'order' and cardinality(v_targets) <> (case v_scope
    when 'products' then (select count(*) from "better_supabase"."products" x where x."id" = any (v_targets) and x."tenant_id" = v_tenant)
    when 'categories' then (select count(*) from "better_supabase"."catalog_categories" x where x."id" = any (v_targets) and x."tenant_id" = v_tenant)
    when 'collections' then (select count(*) from "better_supabase"."product_collections" x where x."id" = any (v_targets) and x."tenant_id" = v_tenant)
    else 0 end) then
    raise exception 'every target is a product, category or collection of this organization' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if (data ->> 'startsAt') is not null and (data ->> 'endsAt') is not null
    and (data ->> 'endsAt')::timestamptz <= (data ->> 'startsAt')::timestamptz then
    raise exception 'endsAt is after startsAt' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if coalesce((data ->> 'usageLimit')::integer, 1) < 1 or coalesce((data ->> 'perCustomerLimit')::integer, 1) < 1 then
    raise exception 'a usage limit is a whole number above zero' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_promotion_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  if v_id is null then
    insert into "better_supabase"."promotions" ("tenant_id", "name", "description", "kind", "discount_bps", "currency", "amount", "min_subtotal", "scope", "target_ids", "starts_at", "ends_at", "usage_limit", "per_customer_limit", "stackable", "priority", "automatic", "active")
    values (v_tenant, data ->> 'name', data ->> 'description', v_kind, v_discount_bps, case when v_kind = 'fixed' or data ->> 'minSubtotal' is not null then v_currency end, case when v_kind = 'fixed' then (case when (data ->> 'amount') ~ '^[0-9]{1,18}$' then (data ->> 'amount')::bigint end) end, (case when (data ->> 'minSubtotal') ~ '^[0-9]{1,18}$' then (data ->> 'minSubtotal')::bigint end), v_scope, v_targets, (data ->> 'startsAt')::timestamptz, (data ->> 'endsAt')::timestamptz, (data ->> 'usageLimit')::integer, (data ->> 'perCustomerLimit')::integer, coalesce((data ->> 'stackable')::boolean, false), coalesce((data ->> 'priority')::integer, 0), coalesce((data ->> 'automatic')::boolean, false), coalesce((data ->> 'active')::boolean, true))
    returning "id" into v_id;
  else
    update "better_supabase"."promotions" x set
      "name" = data ->> 'name',
      "description" = data ->> 'description',
      "kind" = v_kind,
      "discount_bps" = v_discount_bps,
      "currency" = case when v_kind = 'fixed' or data ->> 'minSubtotal' is not null then v_currency end,
      "amount" = case when v_kind = 'fixed' then (case when (data ->> 'amount') ~ '^[0-9]{1,18}$' then (data ->> 'amount')::bigint end) end,
      "min_subtotal" = (case when (data ->> 'minSubtotal') ~ '^[0-9]{1,18}$' then (data ->> 'minSubtotal')::bigint end),
      "scope" = v_scope,
      "target_ids" = v_targets,
      "starts_at" = (data ->> 'startsAt')::timestamptz,
      "ends_at" = (data ->> 'endsAt')::timestamptz,
      "usage_limit" = (data ->> 'usageLimit')::integer,
      "per_customer_limit" = (data ->> 'perCustomerLimit')::integer,
      "stackable" = coalesce((data ->> 'stackable')::boolean, false),
      "priority" = coalesce((data ->> 'priority')::integer, 0),
      "automatic" = coalesce((data ->> 'automatic')::boolean, false),
      "active" = coalesce((data ->> 'active')::boolean, true),
      "updated_at" = now()
    where x."id" = v_id;
  end if;
  if coalesce((data ->> 'active')::boolean, true) then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_promotion_activate"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_promotion_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return jsonb_build_object('id', v_id);
end;
$$;

revoke execute on function "better_supabase"."upsert_promotion"(uuid, uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."upsert_promotion"(uuid, uuid, jsonb)
  to authenticated, service_role;

-- before_promotion_activate(promotion) runs after the write, so it reads
-- the promotion as it will be; raising refuses the activation.
create or replace function "better_supabase"."set_promotion_active" (
  promotion uuid,
  active    boolean
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."promotions" x where x."id" = set_promotion_active.promotion;
  if not found then
    raise exception 'promotion not found' using errcode = 'P0002', hint = 'PROMOTIONS_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.read'), false)) then
    raise exception 'promotion not found' using errcode = 'P0002', hint = 'PROMOTIONS_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.manage'), false)) then
    raise exception 'not allowed to manage these promotions' using errcode = '42501', hint = 'PROMOTIONS_FORBIDDEN';
  end if;
  update "better_supabase"."promotions" x set "active" = set_promotion_active.active, "updated_at" = now()
  where x."id" = set_promotion_active.promotion;
  if set_promotion_active.active then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_promotion_activate"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using set_promotion_active.promotion;
    end if;
  end;
  end if;
  return true;
end;
$$;

revoke execute on function "better_supabase"."set_promotion_active"(uuid, boolean) from public, anon;

grant execute
  on function "better_supabase"."set_promotion_active"(uuid, boolean)
  to authenticated, service_role;

-- Deletes a promotion nobody redeemed; deactivate one that was.
create or replace function "better_supabase"."delete_promotion" (
  promotion uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."promotions" x where x."id" = delete_promotion.promotion;
  if not found then
    return false;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.read'), false)) then
    return false;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.manage'), false)) then
    raise exception 'not allowed to manage these promotions' using errcode = '42501', hint = 'PROMOTIONS_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."promotion_redemptions" x where x."promotion_id" = delete_promotion.promotion) then
    raise exception 'the promotion was redeemed; deactivate it instead' using errcode = '55000', hint = 'PROMOTIONS_IN_USE';
  end if;
  delete from "better_supabase"."promotions" x where x."id" = delete_promotion.promotion;
  return true;
end;
$$;

revoke execute on function "better_supabase"."delete_promotion"(uuid) from public, anon;

grant execute on function "better_supabase"."delete_promotion"(uuid) to authenticated, service_role;

-- Adds codes to a promotion: the given ones, or count generated ones of
-- the prefix and eight random characters. Codes are stored upper case and
-- are unique per organization.
create or replace function "better_supabase"."create_promotion_codes" (
  promotion   uuid,
  codes       text[]  default null,
  count       integer default null,
  prefix      text    default null,
  usage_limit integer default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_code text;
  v_id uuid;
  v_out jsonb := '[]';
  v_prefix text := coalesce(upper(btrim(create_promotion_codes.prefix)), '');
  v_bytes bytea;
  v_attempts integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."promotions" x where x."id" = create_promotion_codes.promotion;
  if not found then
    raise exception 'promotion not found' using errcode = 'P0002', hint = 'PROMOTIONS_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.read'), false)) then
    raise exception 'promotion not found' using errcode = 'P0002', hint = 'PROMOTIONS_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.manage'), false)) then
    raise exception 'not allowed to manage these promotions' using errcode = '42501', hint = 'PROMOTIONS_FORBIDDEN';
  end if;
  if (create_promotion_codes.codes is null) = (create_promotion_codes.count is null) then
    raise exception 'pass codes or a count' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if create_promotion_codes.count is not null and (create_promotion_codes.count < 1 or create_promotion_codes.count > 10000) then
    raise exception 'count is from 1 to 10000' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if create_promotion_codes.usage_limit is not null and create_promotion_codes.usage_limit < 1 then
    raise exception 'a usage limit is a whole number above zero' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if v_prefix !~ '^[A-Z0-9_-]{0,32}$' then
    raise exception 'a prefix has up to 32 letters, digits, dashes or underscores' using errcode = '22023', hint = 'PROMOTIONS_INVALID';
  end if;
  if create_promotion_codes.codes is not null then
    foreach v_code in array create_promotion_codes.codes loop
      v_code := upper(btrim(v_code));
      if v_code is null or v_code !~ '^[A-Z0-9_-]{3,40}$' then
        raise exception 'a code has 3 to 40 letters, digits, dashes or underscores' using errcode = '22023', hint = 'PROMOTIONS_CODE_FORMAT';
      end if;
      begin
        insert into "better_supabase"."promotion_codes" ("tenant_id", "promotion_id", "code", "usage_limit")
        values (v_tenant, create_promotion_codes.promotion, v_code, create_promotion_codes.usage_limit)
        returning "id" into v_id;
      exception when unique_violation then
        raise exception 'another promotion uses this code' using errcode = '23505', hint = 'PROMOTIONS_CODE_TAKEN';
      end;
      v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_id, 'code', v_code));
    end loop;
    return v_out;
  end if;
  while jsonb_array_length(v_out) < create_promotion_codes.count loop
    v_attempts := v_attempts + 1;
    if v_attempts > create_promotion_codes.count * 4 + 10 then
      raise exception 'couldn''t generate enough unique codes; use a longer prefix' using errcode = '55000', hint = 'PROMOTIONS_CODE_SPACE';
    end if;
    v_bytes := extensions.gen_random_bytes(8);
    v_code := v_prefix;
    for i in 0..7 loop
      v_code := v_code || substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', (get_byte(v_bytes, i) % 32) + 1, 1);
    end loop;
    insert into "better_supabase"."promotion_codes" ("tenant_id", "promotion_id", "code", "usage_limit")
    values (v_tenant, create_promotion_codes.promotion, v_code, create_promotion_codes.usage_limit)
    on conflict do nothing
    returning "id" into v_id;
    if v_id is not null then
      v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_id, 'code', v_code));
      v_id := null;
    end if;
  end loop;
  return v_out;
end;
$$;

revoke execute
  on function "better_supabase"."create_promotion_codes"(uuid, text[], integer, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."create_promotion_codes"(uuid, text[], integer, text, integer)
  to authenticated, service_role;

-- Deletes a code nobody redeemed.
create or replace function "better_supabase"."delete_promotion_code" (
  code uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
  v_used integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id", x."redemptions" into v_tenant, v_used from "better_supabase"."promotion_codes" x where x."id" = delete_promotion_code.code;
  if not found then
    return false;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.read'), false)) then
    return false;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'promotions.manage'), false)) then
    raise exception 'not allowed to manage these promotions' using errcode = '42501', hint = 'PROMOTIONS_FORBIDDEN';
  end if;
  if v_used > 0 then
    raise exception 'the code was redeemed' using errcode = '55000', hint = 'PROMOTIONS_IN_USE';
  end if;
  delete from "better_supabase"."promotion_codes" x where x."id" = delete_promotion_code.code;
  return true;
end;
$$;

revoke execute on function "better_supabase"."delete_promotion_code"(uuid) from public, anon;

grant execute
  on function "better_supabase"."delete_promotion_code"(uuid)
  to authenticated, service_role;

-- Puts a code on the caller's open cart. Whether it applies (minimum
-- subtotal, products, stacking) shows when the cart is priced.
create or replace function "better_supabase"."apply_promotion_code" (
  cart uuid,
  code text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_cart record;
  v_code record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."user_id" as owner, x."status" as status
  into v_cart from "better_supabase"."carts" x where x."id" = apply_promotion_code.cart for update;
  if not found or not (auth.role() = 'service_role' or coalesce(v_cart.owner = auth.uid(), false)) then
    raise exception 'cart not found' using errcode = 'P0002', hint = 'ORDERS_CART_NOT_FOUND';
  end if;
  if v_cart.status <> 'open' then
    raise exception 'the cart is no longer open' using errcode = '55000', hint = 'ORDERS_CART_CLOSED';
  end if;
  select k."id" as id, k."code" as code, k."promotion_id" as promotion,
    k."usage_limit" as code_limit, k."redemptions" as code_used,
    x."usage_limit" as usage_limit, x."redemptions" as used
  into v_code
  from "better_supabase"."promotion_codes" k join "better_supabase"."promotions" x on x."id" = k."promotion_id"
  where k."tenant_id" = v_cart.tenant and k."code" = upper(btrim(apply_promotion_code.code))
    and x."active" and (x."starts_at" is null or x."starts_at" <= now())
    and (x."ends_at" is null or x."ends_at" > now());
  if not found then
    raise exception 'this code is unknown or no longer valid' using errcode = 'P0002', hint = 'PROMOTIONS_CODE_INVALID';
  end if;
  if (v_code.code_limit is not null and v_code.code_used >= v_code.code_limit)
    or (v_code.usage_limit is not null and v_code.used >= v_code.usage_limit) then
    raise exception 'this code was used up' using errcode = '55000', hint = 'PROMOTIONS_LIMIT_REACHED';
  end if;
  if (select count(*) from "better_supabase"."cart_promotion_codes" x where x."cart_id" = apply_promotion_code.cart and x."code_id" <> v_code.id) >= 5 then
    raise exception 'a cart holds up to 5 codes' using errcode = '55000', hint = 'PROMOTIONS_TOO_MANY_CODES';
  end if;
  insert into "better_supabase"."cart_promotion_codes" ("tenant_id", "cart_id", "code_id")
  values (v_cart.tenant, apply_promotion_code.cart, v_code.id)
  on conflict do nothing;
  return jsonb_build_object('codeId', v_code.id, 'code', v_code.code, 'promotionId', v_code.promotion);
end;
$$;

revoke execute on function "better_supabase"."apply_promotion_code"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."apply_promotion_code"(uuid, text)
  to authenticated, service_role;

create or replace function "better_supabase"."remove_promotion_code" (
  cart uuid,
  code text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_cart record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."user_id" as owner, x."status" as status
  into v_cart from "better_supabase"."carts" x where x."id" = remove_promotion_code.cart;
  if not found or not (auth.role() = 'service_role' or coalesce(v_cart.owner = auth.uid(), false)) then
    raise exception 'cart not found' using errcode = 'P0002', hint = 'ORDERS_CART_NOT_FOUND';
  end if;
  if v_cart.status <> 'open' then
    raise exception 'the cart is no longer open' using errcode = '55000', hint = 'ORDERS_CART_CLOSED';
  end if;
  delete from "better_supabase"."cart_promotion_codes" x
  where x."cart_id" = remove_promotion_code.cart
    and x."code_id" in (select k."id" from "better_supabase"."promotion_codes" k where k."code" = upper(btrim(remove_promotion_code.code)));
  return found;
end;
$$;

revoke execute on function "better_supabase"."remove_promotion_code"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."remove_promotion_code"(uuid, text)
  to authenticated, service_role;

-- Rounds half to even, like money everywhere else in the commerce blocks.
create or replace function "better_supabase"."round_half_even" (
  p_value numeric
)
  returns bigint
  language sql
  immutable
  set search_path = ''
  as $$
  select case
    when p_value - floor(p_value) > 0.5 then floor(p_value)::bigint + 1
    when p_value - floor(p_value) < 0.5 then floor(p_value)::bigint
    when floor(p_value)::bigint % 2 = 0 then floor(p_value)::bigint
    else floor(p_value)::bigint + 1
  end
$$;

revoke execute
  on function "better_supabase"."round_half_even"(numeric)
  from public, anon, authenticated;

-- The cart's discounts: lines maps a line id to its discount, applied
-- lists the promotions in the order they applied, and problems the codes
-- that don't apply. Promotions run by priority (highest first); a
-- promotion that isn't stackable never combines with another. p_lines
-- are the priced lines (id, productId, subtotal as text). Internal: the
-- orders cart_totals calls it.
create or replace function "better_supabase"."cart_discounts" (
  p_cart  uuid,
  p_lines jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_cart record;
  v_promo record;
  v_reason text;
  v_eligible text[];
  v_base bigint;
  v_rem jsonb;
  v_disc jsonb := '{}';
  v_applied jsonb := '[]';
  v_problems jsonb := '[]';
  v_free boolean := false;
  v_stackable boolean := true;
  v_amount bigint;
  v_left bigint;
  v_share bigint;
  v_line_rem bigint;
  v_id text;
begin
  select x."tenant_id" as tenant, x."user_id" as owner, x."currency" as currency, x."email" as email
  into v_cart from "better_supabase"."carts" x where x."id" = p_cart;
  select coalesce(jsonb_object_agg(e ->> 'id', (e ->> 'subtotal')::bigint), '{}') into v_rem
  from jsonb_array_elements(p_lines) e;
  for v_promo in
    select x."id" as id, x."name" as name, x."kind" as kind, x."discount_bps" as discount_bps,
      x."currency" as currency, x."amount" as amount, x."min_subtotal" as min_subtotal,
      x."scope" as scope, x."target_ids" as targets, x."usage_limit" as usage_limit,
      x."per_customer_limit" as per_customer_limit, x."redemptions" as used, x."stackable" as stackable,
      x."automatic" as automatic,
      (x."active" and (x."starts_at" is null or x."starts_at" <= now())
        and (x."ends_at" is null or x."ends_at" > now())) as live,
      code.id as code_id, code.code as code, code.usage_limit as code_limit, code.used as code_used
    from "better_supabase"."promotions" x
    left join lateral (
      select k."id" as id, k."code" as code, k."usage_limit" as usage_limit, k."redemptions" as used
      from "better_supabase"."cart_promotion_codes" y join "better_supabase"."promotion_codes" k on k."id" = y."code_id"
      where y."cart_id" = p_cart and k."promotion_id" = x."id"
      order by y."created_at", k."id"
      limit 1
    ) code on true
    where x."tenant_id" = v_cart.tenant and (code.id is not null or (x."automatic" and x."active"))
    order by x."priority" desc, x."created_at", x."id"
  loop
    v_reason := null;
    if not v_promo.live then
      v_reason := 'expired';
    elsif (v_promo.usage_limit is not null and v_promo.used >= v_promo.usage_limit)
      or (v_promo.code_limit is not null and v_promo.code_used >= v_promo.code_limit)
      or (v_promo.per_customer_limit is not null
        and (select count(*) from "better_supabase"."promotion_redemptions" y where y."promotion_id" = v_promo.id and y."status" = 'redeemed'
      and (y."customer_id" = v_cart.owner or (v_cart.email is not null and lower(y."email") = lower(v_cart.email)))) >= v_promo.per_customer_limit) then
      v_reason := 'limit_reached';
    elsif v_promo.currency is not null and v_promo.currency <> v_cart.currency then
      v_reason := 'currency';
    else
      select coalesce(array_agg(e ->> 'id' order by n), '{}'), coalesce(sum((e ->> 'subtotal')::bigint), 0)
      into v_eligible, v_base
      from jsonb_array_elements(p_lines) with ordinality as l(e, n)
      where v_promo.scope = 'order'
      or (v_promo.scope = 'products' and (e ->> 'productId')::uuid = any (v_promo.targets))
      or (v_promo.scope = 'categories' and exists (
      with recursive d (id) as (
        select unnest(v_promo.targets)
        union
        select x."id" from "better_supabase"."catalog_categories" x join d on x."parent_id" = d.id
      )
      select 1 from "better_supabase"."product_categories" y where y."product_id" = (e ->> 'productId')::uuid and y."category_id" in (select id from d)
    ))
      or (v_promo.scope = 'collections' and exists (select 1 from "better_supabase"."collection_products" y where y."product_id" = (e ->> 'productId')::uuid and y."collection_id" = any (v_promo.targets)));
      if cardinality(v_eligible) = 0 then
        v_reason := 'not_applicable';
      elsif v_promo.min_subtotal is not null and v_base < v_promo.min_subtotal then
        v_reason := 'min_subtotal';
      elsif jsonb_array_length(v_applied) > 0 and not (v_stackable and v_promo.stackable) then
        v_reason := 'not_combinable';
      end if;
    end if;
    if v_reason is not null then
      if v_promo.code_id is not null then
        v_problems := v_problems || jsonb_build_array(jsonb_build_object('problem', 'promotion_unavailable',
          'promotionId', v_promo.id, 'code', v_promo.code, 'reason', v_reason));
      end if;
      continue;
    end if;
    v_amount := 0;
    if v_promo.kind = 'percentage' then
      foreach v_id in array v_eligible loop
        v_line_rem := (v_rem ->> v_id)::bigint;
        v_share := least("better_supabase"."round_half_even"(v_line_rem::numeric * v_promo.discount_bps / 10000), v_line_rem);
        v_rem := jsonb_set(v_rem, array[v_id], to_jsonb(v_line_rem - v_share));
        v_disc := jsonb_set(v_disc, array[v_id], to_jsonb(coalesce((v_disc ->> v_id)::bigint, 0) + v_share));
        v_amount := v_amount + v_share;
      end loop;
    elsif v_promo.kind = 'fixed' then
      select coalesce(sum((v_rem ->> e)::bigint), 0) into v_base from unnest(v_eligible) e;
      v_left := least(v_promo.amount, v_base);
      if v_base > 0 then
        foreach v_id in array v_eligible loop
          v_line_rem := (v_rem ->> v_id)::bigint;
          v_share := floor(least(v_promo.amount, v_base)::numeric * v_line_rem / v_base)::bigint;
          v_rem := jsonb_set(v_rem, array[v_id], to_jsonb(v_line_rem - v_share));
          v_disc := jsonb_set(v_disc, array[v_id], to_jsonb(coalesce((v_disc ->> v_id)::bigint, 0) + v_share));
          v_left := v_left - v_share;
        end loop;
        foreach v_id in array v_eligible loop
          exit when v_left = 0;
          if (v_rem ->> v_id)::bigint > 0 then
            v_rem := jsonb_set(v_rem, array[v_id], to_jsonb((v_rem ->> v_id)::bigint - 1));
            v_disc := jsonb_set(v_disc, array[v_id], to_jsonb(coalesce((v_disc ->> v_id)::bigint, 0) + 1));
            v_left := v_left - 1;
          end if;
        end loop;
        v_amount := least(v_promo.amount, v_base);
      end if;
    else
      v_free := true;
    end if;
    v_stackable := v_stackable and v_promo.stackable;
    v_applied := v_applied || jsonb_build_array(jsonb_build_object('promotionId', v_promo.id, 'name', v_promo.name,
      'kind', v_promo.kind, 'codeId', v_promo.code_id, 'code', v_promo.code, 'amount', v_amount::text));
  end loop;
  select coalesce(jsonb_object_agg(key, value #>> '{}'), '{}') into v_disc from jsonb_each(v_disc);
  return jsonb_build_object('lines', v_disc, 'applied', v_applied, 'freeShipping', v_free, 'problems', v_problems);
end;
$$;

revoke execute
  on function "better_supabase"."cart_discounts"(uuid, jsonb)
  from public, anon, authenticated;

-- Records the order's promotions inside checkout. The promotion row lock
-- keeps usage limits under concurrent checkouts; a limit reached since the
-- cart was priced fails the checkout (PROMOTIONS_LIMIT_REACHED).
-- Internal: the orders place_order calls it.
create or replace function "better_supabase"."redeem_promotions" (
  p_order   uuid,
  p_applied jsonb
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_order record;
  v_entry jsonb;
  v_promo record;
  v_code record;
  v_id uuid;
  v_count integer := 0;
begin
  select x."id" as id, x."tenant_id" as tenant, x."customer_id" as customer, x."email" as email,
    x."currency" as currency
  into v_order from "better_supabase"."orders" x where x."id" = p_order;
  for v_entry in select e from jsonb_array_elements(coalesce(p_applied, '[]'::jsonb)) e loop
    select x."id" as id, x."usage_limit" as usage_limit, x."per_customer_limit" as per_customer_limit,
      x."redemptions" as used
    into v_promo from "better_supabase"."promotions" x where x."id" = (v_entry ->> 'promotionId')::uuid for update;
    if not found or (v_promo.usage_limit is not null and v_promo.used >= v_promo.usage_limit)
      or (v_promo.per_customer_limit is not null
        and (select count(*) from "better_supabase"."promotion_redemptions" y where y."promotion_id" = v_promo.id and y."status" = 'redeemed'
      and (y."customer_id" = v_order.customer or (v_order.email is not null and lower(y."email") = lower(v_order.email)))) >= v_promo.per_customer_limit) then
      raise exception 'a promotion on this cart reached its usage limit' using errcode = '55000', hint = 'PROMOTIONS_LIMIT_REACHED';
    end if;
    if v_entry ->> 'codeId' is not null then
      select x."usage_limit" as usage_limit, x."redemptions" as used
      into v_code from "better_supabase"."promotion_codes" x where x."id" = (v_entry ->> 'codeId')::uuid for update;
      if not found or (v_code.usage_limit is not null and v_code.used >= v_code.usage_limit) then
        raise exception 'a code on this cart was used up' using errcode = '55000', hint = 'PROMOTIONS_LIMIT_REACHED';
      end if;
      update "better_supabase"."promotion_codes" x set "redemptions" = x."redemptions" + 1 where x."id" = (v_entry ->> 'codeId')::uuid;
    end if;
    update "better_supabase"."promotions" x set "redemptions" = x."redemptions" + 1 where x."id" = v_promo.id;
    insert into "better_supabase"."promotion_redemptions" ("tenant_id", "promotion_id", "code_id", "order_id", "customer_id",
      "email", "currency", "amount")
    values (v_order.tenant, v_promo.id, (v_entry ->> 'codeId')::uuid, v_order.id, v_order.customer, lower(v_order.email),
      v_order.currency, (v_entry ->> 'amount')::bigint)
    returning "id" into v_id;
    perform "better_supabase".emit_event('promotion.redeemed', jsonb_build_object('organizationId', v_order.tenant, 'id', v_id, 'promotionId', v_promo.id, 'code', v_entry ->> 'code', 'orderId', v_order.id, 'currency', v_order.currency, 'amount', v_entry ->> 'amount'), 'promotion-redemptions/' || v_id::text, (v_order.tenant)::text, null, 'better-supabase/promotions');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."redeem_promotions"(uuid, jsonb)
  from public, anon, authenticated;

-- Gives a cancelled order's redemptions back to their limits. Internal:
-- the orders cancel_order and expire_orders call it.
create or replace function "better_supabase"."release_promotions" (
  p_order uuid
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row record;
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."promotion_redemptions" x set "status" = 'released', "released_at" = now()
    where x."order_id" = p_order and x."status" = 'redeemed'
    returning x."promotion_id" as promotion, x."code_id" as code
  loop
    update "better_supabase"."promotions" x set "redemptions" = greatest(x."redemptions" - 1, 0) where x."id" = v_row.promotion;
    if v_row.code is not null then
      update "better_supabase"."promotion_codes" x set "redemptions" = greatest(x."redemptions" - 1, 0) where x."id" = v_row.code;
    end if;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."release_promotions"(uuid)
  from public, anon, authenticated;

-- Moves the codes of a cart merged into another, up to what a cart
-- holds. Internal: the orders merge_carts calls it.
create or replace function "better_supabase"."move_cart_codes" (
  p_from uuid,
  p_to   uuid
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  insert into "better_supabase"."cart_promotion_codes" ("tenant_id", "cart_id", "code_id")
  select x."tenant_id", p_to, x."code_id"
  from "better_supabase"."cart_promotion_codes" x
  where x."cart_id" = p_from
    and not exists (select 1 from "better_supabase"."cart_promotion_codes" y where y."cart_id" = p_to and y."code_id" = x."code_id")
  order by x."created_at"
  limit greatest(5 - (select count(*) from "better_supabase"."cart_promotion_codes" y where y."cart_id" = p_to), 0);
  get diagnostics v_count = row_count;
  delete from "better_supabase"."cart_promotion_codes" x where x."cart_id" = p_from;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."move_cart_codes"(uuid, uuid)
  from public, anon, authenticated;

-- The document's discounts in the order they apply, under the table's read
-- policy: promotions.read, or the document's own read permission.
create or replace function "better_supabase"."list_document_discounts" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'kind', x."kind", 'discountBps', x."discount_bps",
      'amount', x."amount"::text, 'currency', x."currency", 'label', x."label",
      'promotionId', x."promotion_id", 'codeId', x."code_id", 'sequence', x."sequence") order by x."sequence", x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."document_discounts" x where x."subject_id" = list_document_discounts.subject_id and x."subject_type" = list_document_discounts.subject_type)
$$;

revoke execute on function "better_supabase"."list_document_discounts"(text, uuid) from public, anon;

grant execute
  on function "better_supabase"."list_document_discounts"(text, uuid)
  to authenticated, service_role;

-- Replaces a document's own discounts, the ones no promotion gave:
-- discounts is a list of { kind (percentage or fixed), discountBps or amount
-- (minor units as text, in the document's currency), label }. They apply
-- first, in list order; the promotions' discounts follow. Only a document
-- whose lines can change takes it, as a caller who may edit the document.
create or replace function "better_supabase"."set_document_discounts" (
  subject_type text,
  subject_id   uuid,
  discounts    jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_doc record;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_document_discounts.subject_type = 'quote' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" in ('draft', 'changes_requested') as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.write'), false)) as writable
    into v_doc from "better_supabase"."quotes" x where x."id" = set_document_discounts.subject_id for update;
  elsif set_document_discounts.subject_type = 'invoice' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" = 'draft' as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.write'), false)) as writable
    into v_doc from "better_supabase"."invoices" x where x."id" = set_document_discounts.subject_id for update;
  else
    raise exception 'subject_type is a document type that blocks.promotions.options.documents names' using errcode = '22023', hint = 'PROMOTIONS_DOCUMENT_TYPE';
  end if;
  if not found or not v_doc.readable then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'PROMOTIONS_DOCUMENT_NOT_FOUND';
  end if;
  if not v_doc.writable then
    raise exception 'you may not change the discounts of this document' using errcode = '42501', hint = 'PROMOTIONS_DOCUMENT_FORBIDDEN';
  end if;
  if not v_doc.open then
    raise exception 'the document is locked: only a draft or open document changes its discounts' using errcode = '55000', hint = 'PROMOTIONS_DOCUMENT_LOCKED';
  end if;
  if jsonb_typeof(set_document_discounts.discounts) is distinct from 'array' then
    raise exception 'discounts is a list' using errcode = '22023', hint = 'PROMOTIONS_DISCOUNT_INVALID';
  end if;
  v_count := jsonb_array_length(set_document_discounts.discounts);
  if v_count > 20 then
    raise exception 'a document holds up to 20 discounts' using errcode = '22023', hint = 'PROMOTIONS_DISCOUNT_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(set_document_discounts.discounts) e
    where jsonb_typeof(e) is distinct from 'object'
      or coalesce(e ->> 'kind', '') not in ('percentage', 'fixed')
      or (e ->> 'kind' = 'percentage' and (coalesce(e ->> 'discountBps', '') !~ '^[0-9]{1,5}$'
        or (e ->> 'discountBps')::integer <= 0 or (e ->> 'discountBps')::integer > 10000))
      or (e ->> 'kind' = 'fixed' and coalesce((case when (e ->> 'amount') ~ '^[0-9]{1,18}$' then (e ->> 'amount')::bigint end), 0) <= 0)
      or (e ->> 'kind' = 'fixed' and e ? 'currency' and e ->> 'currency' is distinct from v_doc.currency)
      or (e ->> 'label' is not null and length(e ->> 'label') not between 1 and 200)
  ) then
    raise exception 'a discount is a percentage of 1 to 10000 basis points or a fixed amount above zero in the document''s currency, with a label of up to 200 characters' using errcode = '22023', hint = 'PROMOTIONS_DISCOUNT_INVALID';
  end if;
  delete from "better_supabase"."document_discounts" x
  where x."subject_id" = set_document_discounts.subject_id and x."subject_type" = set_document_discounts.subject_type
    and x."promotion_id" is null;
  insert into "better_supabase"."document_discounts" ("tenant_id", "subject_type", "subject_id", "kind", "discount_bps", "currency", "amount", "label", "sequence")
  select v_doc.tenant, set_document_discounts.subject_type, set_document_discounts.subject_id, e ->> 'kind',
    case when e ->> 'kind' = 'percentage' then (e ->> 'discountBps')::integer end,
    case when e ->> 'kind' = 'fixed' then v_doc.currency end,
    case when e ->> 'kind' = 'fixed' then (case when (e ->> 'amount') ~ '^[0-9]{1,18}$' then (e ->> 'amount')::bigint end) end,
    nullif(e ->> 'label', ''), n::integer
  from jsonb_array_elements(set_document_discounts.discounts) with ordinality as l(e, n);
  update "better_supabase"."document_discounts" x set "sequence" = v_count + o.n
  from (
    select y."id" as id, row_number() over (order by y."sequence", y."created_at", y."id") as n
    from "better_supabase"."document_discounts" y
    where y."subject_id" = set_document_discounts.subject_id and y."subject_type" = set_document_discounts.subject_type
      and y."promotion_id" is not null
  ) o
  where x."id" = o.id;
  if set_document_discounts.subject_type = 'quote' then
    perform "better_supabase"."set_quote_lines_recount"(set_document_discounts.subject_id);
  elsif set_document_discounts.subject_type = 'invoice' then
    perform "better_supabase"."set_invoice_lines_recount"(set_document_discounts.subject_id);
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'kind', x."kind", 'discountBps', x."discount_bps",
      'amount', x."amount"::text, 'currency', x."currency", 'label', x."label",
      'promotionId', x."promotion_id", 'codeId', x."code_id", 'sequence', x."sequence") order by x."sequence", x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."document_discounts" x where x."subject_id" = set_document_discounts.subject_id and x."subject_type" = set_document_discounts.subject_type);
end;
$$;

revoke execute
  on function "better_supabase"."set_document_discounts"(text, uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."set_document_discounts"(text, uuid, jsonb)
  to authenticated, service_role;

-- Applies a promotion code to a document as a discount after the document's
-- other discounts, and redeems it for the document. A document takes an
-- order-wide percentage or fixed promotion that is active, inside its dates,
-- under its usage limits, in the document's currency and at or above its
-- minimum subtotal (the document's subtotal before the promotion); a
-- promotion that isn't stackable never combines with another one. Applying
-- the same promotion again returns its discount and changes nothing.
create or replace function "better_supabase"."apply_document_promotion" (
  subject_type text,
  subject_id   uuid,
  code         text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_doc record;
  v_code record;
  v_existing record;
  v_discount uuid;
  v_redemption uuid;
  v_amount bigint;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if apply_document_promotion.subject_type = 'quote' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" in ('draft', 'changes_requested') as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.write'), false)) as writable
    into v_doc from "better_supabase"."quotes" x where x."id" = apply_document_promotion.subject_id for update;
  elsif apply_document_promotion.subject_type = 'invoice' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" = 'draft' as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.write'), false)) as writable
    into v_doc from "better_supabase"."invoices" x where x."id" = apply_document_promotion.subject_id for update;
  else
    raise exception 'subject_type is a document type that blocks.promotions.options.documents names' using errcode = '22023', hint = 'PROMOTIONS_DOCUMENT_TYPE';
  end if;
  if not found or not v_doc.readable then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'PROMOTIONS_DOCUMENT_NOT_FOUND';
  end if;
  if not v_doc.writable then
    raise exception 'you may not change the discounts of this document' using errcode = '42501', hint = 'PROMOTIONS_DOCUMENT_FORBIDDEN';
  end if;
  if not v_doc.open then
    raise exception 'the document is locked: only a draft or open document changes its discounts' using errcode = '55000', hint = 'PROMOTIONS_DOCUMENT_LOCKED';
  end if;
  select k."id" as id, k."code" as code, k."promotion_id" as promotion,
    k."usage_limit" as code_limit, k."redemptions" as code_used
  into v_code
  from "better_supabase"."promotion_codes" k join "better_supabase"."promotions" x on x."id" = k."promotion_id"
  where k."tenant_id" = v_doc.tenant and k."code" = upper(btrim(apply_document_promotion.code))
    and x."active" and (x."starts_at" is null or x."starts_at" <= now())
    and (x."ends_at" is null or x."ends_at" > now());
  if not found then
    raise exception 'this code is unknown or no longer valid' using errcode = 'P0002', hint = 'PROMOTIONS_CODE_INVALID';
  end if;
  select x."id" as id, x."code_id" as code into v_existing from "better_supabase"."document_discounts" x
  where x."subject_id" = apply_document_promotion.subject_id and x."subject_type" = apply_document_promotion.subject_type
    and x."promotion_id" = v_code.promotion;
  if found then
    return jsonb_build_object('discountId', v_existing.id, 'promotionId', v_code.promotion, 'codeId', v_existing.code,
      'code', v_code.code, 'applied', false,
      'amount', (select y."amount"::text from "better_supabase"."promotion_redemptions" y where y."document_id" = apply_document_promotion.subject_id
        and y."document_type" = apply_document_promotion.subject_type and y."promotion_id" = v_code.promotion));
  end if;
  -- The promotion row lock keeps its usage limit under concurrent redemptions.
  perform 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion for update;
  if exists (select 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion
      and x."usage_limit" is not null and x."redemptions" >= x."usage_limit")
    or exists (select 1 from "better_supabase"."promotion_codes" x where x."id" = v_code.id
      and x."usage_limit" is not null and x."redemptions" >= x."usage_limit") then
    raise exception 'this code was used up' using errcode = '55000', hint = 'PROMOTIONS_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion
      and (x."kind" not in ('percentage', 'fixed') or x."scope" <> 'order')) then
    raise exception 'a document takes an order-wide percentage or fixed promotion' using errcode = '22023', hint = 'PROMOTIONS_NOT_APPLICABLE';
  end if;
  if exists (select 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion and x."per_customer_limit" is not null) then
    raise exception 'a promotion with a per-customer limit applies to carts only' using errcode = '22023', hint = 'PROMOTIONS_NOT_APPLICABLE';
  end if;
  if exists (select 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion
      and x."currency" is not null and x."currency"::text <> v_doc.currency) then
    raise exception 'the promotion is in another currency than the document' using errcode = '22023', hint = 'PROMOTIONS_NOT_APPLICABLE';
  end if;
  if exists (select 1 from "better_supabase"."promotions" x where x."id" = v_code.promotion
      and x."min_subtotal" is not null and v_doc.subtotal < x."min_subtotal") then
    raise exception 'the subtotal of the document is below the minimum of the promotion' using errcode = '22023', hint = 'PROMOTIONS_NOT_APPLICABLE';
  end if;
  if exists (
    select 1 from "better_supabase"."document_discounts" y join "better_supabase"."promotions" x on x."id" = y."promotion_id"
    where y."subject_id" = apply_document_promotion.subject_id and y."subject_type" = apply_document_promotion.subject_type
      and not (x."stackable" and (select z."stackable" from "better_supabase"."promotions" z where z."id" = v_code.promotion))
  ) then
    raise exception 'the promotion does not combine with the other promotion on the document' using errcode = '22023', hint = 'PROMOTIONS_NOT_APPLICABLE';
  end if;
  insert into "better_supabase"."document_discounts" ("tenant_id", "subject_type", "subject_id", "kind", "discount_bps", "currency", "amount", "label", "promotion_id", "code_id", "sequence")
  select v_doc.tenant, apply_document_promotion.subject_type, apply_document_promotion.subject_id, x."kind",
    x."discount_bps", case when x."kind" = 'fixed' then x."currency" end, x."amount", left(x."name", 200), x."id", v_code.id,
    coalesce((select max(y."sequence") from "better_supabase"."document_discounts" y where y."subject_id" = apply_document_promotion.subject_id
      and y."subject_type" = apply_document_promotion.subject_type), 0) + 1
  from "better_supabase"."promotions" x where x."id" = v_code.promotion
  returning "id" into v_discount;
  if apply_document_promotion.subject_type = 'quote' then
    perform "better_supabase"."set_quote_lines_recount"(apply_document_promotion.subject_id);
  elsif apply_document_promotion.subject_type = 'invoice' then
    perform "better_supabase"."set_invoice_lines_recount"(apply_document_promotion.subject_id);
  end if;
  v_amount := coalesce(case when apply_document_promotion.subject_type = 'quote' then (select x."discount_total" from "better_supabase"."quotes" x where x."id" = apply_document_promotion.subject_id) end, 0)
    + coalesce(case when apply_document_promotion.subject_type = 'invoice' then (select x."discount_total" from "better_supabase"."invoices" x where x."id" = apply_document_promotion.subject_id) end, 0) - v_doc.discount_total;
  v_amount := greatest(coalesce(v_amount, 0), 0);
  update "better_supabase"."promotion_codes" x set "redemptions" = x."redemptions" + 1 where x."id" = v_code.id;
  update "better_supabase"."promotions" x set "redemptions" = x."redemptions" + 1 where x."id" = v_code.promotion;
  update "better_supabase"."promotion_redemptions" x set "status" = 'redeemed', "code_id" = v_code.id, "amount" = v_amount,
    "currency" = v_doc.currency, "released_at" = null
  where x."document_id" = apply_document_promotion.subject_id and x."document_type" = apply_document_promotion.subject_type
    and x."promotion_id" = v_code.promotion
  returning x."id" into v_redemption;
  if v_redemption is null then
    insert into "better_supabase"."promotion_redemptions" ("tenant_id", "promotion_id", "code_id", "document_type", "document_id", "currency", "amount")
    values (v_doc.tenant, v_code.promotion, v_code.id, apply_document_promotion.subject_type, apply_document_promotion.subject_id, v_doc.currency, v_amount)
    returning "id" into v_redemption;
  end if;
  perform "better_supabase".emit_event('promotion.redeemed', jsonb_strip_nulls(jsonb_build_object('organizationId', v_doc.tenant, 'id', v_redemption, 'promotionId', v_code.promotion, 'code', v_code.code, 'orderId', null, 'documentType', apply_document_promotion.subject_type, 'documentId', apply_document_promotion.subject_id::text, 'currency', v_doc.currency, 'amount', v_amount::text)), 'promotion-redemptions/' || v_redemption::text, (v_doc.tenant)::text, null, 'better-supabase/promotions');
  return jsonb_build_object('discountId', v_discount, 'promotionId', v_code.promotion, 'codeId', v_code.id,
    'code', v_code.code, 'applied', true, 'amount', v_amount::text);
end;
$$;

revoke execute
  on function "better_supabase"."apply_document_promotion"(text, uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."apply_document_promotion"(text, uuid, text)
  to authenticated, service_role;

-- Takes a promotion code's discount off a document and releases its
-- redemption, so the code and the promotion count one use less. Resolves to
-- false when the document didn't hold the code.
create or replace function "better_supabase"."remove_document_promotion" (
  subject_type text,
  subject_id   uuid,
  code         text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_doc record;
  v_removed record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if remove_document_promotion.subject_type = 'quote' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" in ('draft', 'changes_requested') as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'quotes.write'), false)) as writable
    into v_doc from "better_supabase"."quotes" x where x."id" = remove_document_promotion.subject_id for update;
  elsif remove_document_promotion.subject_type = 'invoice' then
    select x."tenant_id" as tenant, x."currency"::text as currency,
      x."subtotal" as subtotal, x."discount_total" as discount_total, x."status" = 'draft' as open,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.read'), false)) as readable,
      (coalesce(auth.role(), '') = 'service_role' or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.write'), false)) as writable
    into v_doc from "better_supabase"."invoices" x where x."id" = remove_document_promotion.subject_id for update;
  else
    raise exception 'subject_type is a document type that blocks.promotions.options.documents names' using errcode = '22023', hint = 'PROMOTIONS_DOCUMENT_TYPE';
  end if;
  if not found or not v_doc.readable then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'PROMOTIONS_DOCUMENT_NOT_FOUND';
  end if;
  if not v_doc.writable then
    raise exception 'you may not change the discounts of this document' using errcode = '42501', hint = 'PROMOTIONS_DOCUMENT_FORBIDDEN';
  end if;
  if not v_doc.open then
    raise exception 'the document is locked: only a draft or open document changes its discounts' using errcode = '55000', hint = 'PROMOTIONS_DOCUMENT_LOCKED';
  end if;
  delete from "better_supabase"."document_discounts" x
  where x."subject_id" = remove_document_promotion.subject_id and x."subject_type" = remove_document_promotion.subject_type
    and x."code_id" in (select k."id" from "better_supabase"."promotion_codes" k
      where k."tenant_id" = v_doc.tenant and k."code" = upper(btrim(remove_document_promotion.code)))
  returning x."promotion_id" as promotion, x."code_id" as code into v_removed;
  if not found then
    return false;
  end if;
  update "better_supabase"."promotion_redemptions" x set "status" = 'released', "released_at" = now()
  where x."document_id" = remove_document_promotion.subject_id and x."document_type" = remove_document_promotion.subject_type
    and x."promotion_id" = v_removed.promotion and x."status" = 'redeemed';
  if found then
    update "better_supabase"."promotions" x set "redemptions" = greatest(x."redemptions" - 1, 0) where x."id" = v_removed.promotion;
    update "better_supabase"."promotion_codes" x set "redemptions" = greatest(x."redemptions" - 1, 0) where x."id" = v_removed.code;
  end if;
  if remove_document_promotion.subject_type = 'quote' then
    perform "better_supabase"."set_quote_lines_recount"(remove_document_promotion.subject_id);
  elsif remove_document_promotion.subject_type = 'invoice' then
    perform "better_supabase"."set_invoice_lines_recount"(remove_document_promotion.subject_id);
  end if;
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."remove_document_promotion"(text, uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."remove_document_promotion"(text, uuid, text)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."promotions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."promotions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."promotions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."promotions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."promotion_codes"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."promotion_codes"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."promotion_codes"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."promotion_codes"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."cart_promotion_codes"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))) or exists
      (select 1 from "better_supabase"."carts" x
      where x."id" = "cart_id" and x."user_id" = (select auth.uid())))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."cart_promotion_codes"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."cart_promotion_codes"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."cart_promotion_codes"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."promotion_redemptions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))) or
      "customer_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."promotion_redemptions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."promotion_redemptions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."promotion_redemptions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."document_discounts"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('promotions.read'))))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('quotes.read'))))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."document_discounts"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."document_discounts"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."document_discounts"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "cart_promotion_codes_tenant_idx"
  on "better_supabase"."cart_promotion_codes" ("tenant_id");

create index "promotion_redemptions_tenant_idx"
  on "better_supabase"."promotion_redemptions" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."promotions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What promotions declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_promotions"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"promotions","level":5,"operations":{"manage":"promotions.manage","read":"promotions.read"},"tables":[
  {"name":"better_supabase.promotions","table":"\"better_supabase\".\"promotions\"","tenant":"tenant_id"},
  {"name":"better_supabase.promotion_codes","table":"\"better_supabase\".\"promotion_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.cart_promotion_codes","table":"\"better_supabase\".\"cart_promotion_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.promotion_redemptions","table":"\"better_supabase\".\"promotion_redemptions\"","tenant":"tenant_id"},
  {"name":"better_supabase.document_discounts","table":"\"better_supabase\".\"document_discounts\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_promotions"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_promotions"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.promotions deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"promotion","event_prefix":"promotion"}');

-- blocks.promotions.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_promotion" (
  tenant    uuid,
  promotion uuid,
  data      jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_promotion"($1, $2, $3) $$;

revoke execute on function "api"."upsert_promotion"(uuid, uuid, jsonb) from public, anon;

grant execute on function "api"."upsert_promotion"(uuid, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."set_promotion_active" (
  promotion uuid,
  active    boolean
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_promotion_active"($1, $2) $$;

revoke execute on function "api"."set_promotion_active"(uuid, boolean) from public, anon;

grant execute on function "api"."set_promotion_active"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."delete_promotion" (
  promotion uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_promotion"($1) $$;

revoke execute on function "api"."delete_promotion"(uuid) from public, anon;

grant execute on function "api"."delete_promotion"(uuid) to authenticated, service_role;

create or replace function "api"."create_promotion_codes" (
  promotion   uuid,
  codes       text[]  default null,
  count       integer default null,
  prefix      text    default null,
  usage_limit integer default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_promotion_codes"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."create_promotion_codes"(uuid, text[], integer, text, integer)
  from public, anon;

grant execute
  on function "api"."create_promotion_codes"(uuid, text[], integer, text, integer)
  to authenticated, service_role;

create or replace function "api"."delete_promotion_code" (
  code uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_promotion_code"($1) $$;

revoke execute on function "api"."delete_promotion_code"(uuid) from public, anon;

grant execute on function "api"."delete_promotion_code"(uuid) to authenticated, service_role;

create or replace function "api"."apply_promotion_code" (
  cart uuid,
  code text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."apply_promotion_code"($1, $2) $$;

revoke execute on function "api"."apply_promotion_code"(uuid, text) from public, anon;

grant execute on function "api"."apply_promotion_code"(uuid, text) to authenticated, service_role;

create or replace function "api"."remove_promotion_code" (
  cart uuid,
  code text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."remove_promotion_code"($1, $2) $$;

revoke execute on function "api"."remove_promotion_code"(uuid, text) from public, anon;

grant execute on function "api"."remove_promotion_code"(uuid, text) to authenticated, service_role;

create or replace function "api"."list_document_discounts" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_document_discounts"($1, $2) $$;

revoke execute on function "api"."list_document_discounts"(text, uuid) from public, anon;

grant execute on function "api"."list_document_discounts"(text, uuid) to authenticated, service_role;

create or replace function "api"."set_document_discounts" (
  subject_type text,
  subject_id   uuid,
  discounts    jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_document_discounts"($1, $2, $3) $$;

revoke execute on function "api"."set_document_discounts"(text, uuid, jsonb) from public, anon;

grant execute
  on function "api"."set_document_discounts"(text, uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."apply_document_promotion" (
  subject_type text,
  subject_id   uuid,
  code         text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."apply_document_promotion"($1, $2, $3) $$;

revoke execute on function "api"."apply_document_promotion"(text, uuid, text) from public, anon;

grant execute
  on function "api"."apply_document_promotion"(text, uuid, text)
  to authenticated, service_role;

create or replace function "api"."remove_document_promotion" (
  subject_type text,
  subject_id   uuid,
  code         text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."remove_document_promotion"($1, $2, $3) $$;

revoke execute on function "api"."remove_document_promotion"(text, uuid, text) from public, anon;

grant execute
  on function "api"."remove_document_promotion"(text, uuid, text)
  to authenticated, service_role;
