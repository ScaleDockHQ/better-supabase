import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, lifecycleGrant, SERVICE_CALLER } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("CATALOG_FORBIDDEN", message, "42501");

/**
 * Catalog extensions for B9 (supplier catalog batch + fields) and B16
 * (`find_variants_by_code`, `fits` relation kind, `product_bundle_items`,
 * `explode_bundle`).
 */
export function catalogExtensionsSql(ctx: BlockSqlContext): string {
  const products = ctx.table("products");
  const variants = ctx.table("variants");
  const v = (col: string): string => ctx.col("variants", col);
  const tc = ctx.col("products", "tenant");

  const stc = ctx.hasTable("supplierItems")
    ? ctx.col("supplierItems", "tenant")
    : tc;

  const manage = ctx.permission("manage", OPERATIONS["catalog.manage"]);
  const read = ctx.permission("read", OPERATIONS["catalog.read"]);

  const supplierItems = ctx.hasTable("supplierItems")
    ? ctx.table("supplierItems")
    : `${ctx.schema}.supplier_items`;

  const bundleItems = ctx.table("bundleItems");
  const hasIdentifiers = ctx.hasTable("identifiers");
  const identifiers = hasIdentifiers ? ctx.table("identifiers") : null;

  const hasSupplierItems = ctx.hasTable("supplierItems");

  const supplierAlter = hasSupplierItems
    ? `
alter table ${supplierItems}
  add column if not exists available_quantity numeric,
  add column if not exists availability_as_of_at timestamptz,
  add column if not exists lead_days integer,
  add column if not exists pack_size numeric not null default 1 check (pack_size > 0),
  add column if not exists min_purchase_quantity numeric,
  add column if not exists price_breaks jsonb not null default '[]'::jsonb,
  add column if not exists discontinued boolean not null default false,
  add column if not exists replaced_by text,
  add column if not exists gtin text,
  add column if not exists mpn text,
  add column if not exists content_hash text;

create or replace function ${ctx.fn("upsert_supplier_items")}(
  tenant uuid,
  supplier uuid,
  items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _item jsonb;
  _inserted integer := 0;
  _updated integer := 0;
  _unchanged integer := 0;
  _existing_hash text;
  _existing_id uuid;
  _code text;
  _hash text;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("upsert_supplier_items.tenant", manage)}) then
    ${forbidden("not allowed to manage supplier items")}
  end if;
  for _item in select value from jsonb_array_elements(coalesce(items, '[]'::jsonb)) loop
    _code := _item->>'supplierCode';
    _hash := _item->>'hash';
    select id, content_hash into _existing_id, _existing_hash
    from ${supplierItems}
    where ${stc} = tenant and supplier_id = supplier and code = _code
    limit 1;

    if _existing_id is not null and _hash is not null and _existing_hash = _hash then
      _unchanged := _unchanged + 1;
      continue;
    end if;

    if _existing_id is null then
      insert into ${supplierItems} (
        ${stc}, supplier_id, code, description, currency, price,
        available_quantity, availability_as_of_at, lead_days, pack_size,
        min_purchase_quantity, price_breaks, discontinued, replaced_by,
        gtin, mpn, content_hash
      ) values (
        tenant, supplier, _code, coalesce(_item->>'title', _code),
        coalesce(_item->>'currency', 'EUR'),
        coalesce((_item->>'unitCost')::numeric, 0),
        (_item->>'availableQuantity')::numeric,
        (_item->>'availabilityAsOf')::timestamptz,
        (_item->>'leadDays')::integer,
        coalesce((_item->>'packSize')::numeric, 1),
        (_item->>'minOrderQuantity')::numeric,
        coalesce(_item->'priceBreaks', '[]'::jsonb),
        coalesce((_item->>'discontinued')::boolean, false),
        _item->>'replacedBy',
        _item->>'gtin',
        _item->>'mpn',
        _hash
      );
      _inserted := _inserted + 1;
    else
      update ${supplierItems} set
        description = coalesce(_item->>'title', description),
        price = coalesce((_item->>'unitCost')::numeric, price),
        available_quantity = coalesce((_item->>'availableQuantity')::numeric, available_quantity),
        availability_as_of_at = coalesce((_item->>'availabilityAsOf')::timestamptz, availability_as_of_at),
        lead_days = coalesce((_item->>'leadDays')::integer, lead_days),
        pack_size = coalesce((_item->>'packSize')::numeric, pack_size),
        min_purchase_quantity = coalesce((_item->>'minOrderQuantity')::numeric, min_purchase_quantity),
        price_breaks = coalesce(_item->'priceBreaks', price_breaks),
        discontinued = coalesce((_item->>'discontinued')::boolean, discontinued),
        replaced_by = coalesce(_item->>'replacedBy', replaced_by),
        gtin = coalesce(_item->>'gtin', gtin),
        mpn = coalesce(_item->>'mpn', mpn),
        content_hash = coalesce(_hash, content_hash),
        updated_at = now()
      where id = _existing_id;
      _updated := _updated + 1;
    end if;
  end loop;
  return jsonb_build_object(
    'inserted', _inserted,
    'updated', _updated,
    'unchanged', _unchanged
  );
end;
$$;

create or replace function ${ctx.fn("page_supplier_items")}(
  tenant uuid,
  filters jsonb default '{}'::jsonb,
  after_id uuid default null,
  max_rows integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _rows jsonb;
  _q text := nullif(filters->>'q', '');
  _supplier uuid := nullif(filters->>'supplierId', '')::uuid;
  _limit integer := least(greatest(coalesce(max_rows, 50), 1), 200);
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("tenant", read)}) then
    ${forbidden("not allowed to read catalog")}
  end if;
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into _rows
  from (
    select *
    from ${supplierItems}
    where ${stc} = tenant
      and (_supplier is null or supplier_id = _supplier)
      and (_q is null or code ilike '%' || _q || '%' or gtin = _q or mpn = _q or description ilike '%' || _q || '%')
      and (after_id is null or id > after_id)
    order by id asc
    limit _limit
  ) r;
  return jsonb_build_object('items', _rows);
end;
$$;
`
    : "";

  return `
-- B9 & B16: supplier catalog batch, variant code lookup, sales bundles
${supplierAlter}

create table if not exists ${bundleItems} (
  id uuid primary key default gen_random_uuid(),
  ${tc} uuid not null,
  bundle_variant_id uuid not null references ${variants}(${v("id")}) on delete cascade,
  component_variant_id uuid not null references ${variants}(${v("id")}) on delete restrict,
  quantity numeric not null check (quantity > 0),
  created_at timestamptz not null default now(),
  unique (bundle_variant_id, component_variant_id)
);

alter table ${bundleItems} enable row level security;
${lifecycleGrant(bundleItems)}
create index if not exists bsb_${ctx.tableName("bundleItems").name}_tenant_idx on ${bundleItems} (${tc});
create index if not exists bsb_${ctx.tableName("bundleItems").name}_component_idx on ${bundleItems} (component_variant_id);

create or replace function ${ctx.fn("find_variants_by_code")}(
  tenant uuid,
  code text,
  party uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _rows jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("tenant", read)}) then
    ${forbidden("not allowed to read catalog")}
  end if;
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into _rows
  from (
    select v.${v("id")} as id, v.${v("sku")} as sku, v.${v("product")} as product_id
    from ${variants} v
    join ${products} p on p.${ctx.col("products", "id")} = v.${v("product")}
    where p.${ctx.col("products", "tenant")} = tenant
      and (
        v.${v("sku")} = code${
          identifiers
            ? `
        or exists (
          select 1 from ${identifiers} vi
          where vi.variant_id = v.${v("id")} and vi.value = code
        )`
            : ""
        }
      )
    limit 20
  ) r;
  return _rows;
end;
$$;

create or replace function ${ctx.fn("explode_bundle")}(
  variant uuid,
  quantity numeric default 1
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _rows jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'variantId', component_variant_id,
    'quantity', bi.quantity * explode_bundle.quantity
  )), '[]'::jsonb) into _rows
  from ${bundleItems} bi
  where bi.bundle_variant_id = variant;
  return _rows;
end;
$$;
`;
}

export function catalogExtensionsContract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "find_variants_by_code",
      args: ["{id}", "text", "uuid"],
      returns: "jsonb",
    },
    { name: "explode_bundle", args: ["uuid", "numeric"], returns: "jsonb" },
  ];
}
