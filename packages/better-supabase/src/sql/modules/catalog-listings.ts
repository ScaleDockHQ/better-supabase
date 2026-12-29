import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import {
  loadRecord,
  loadRecordUnguarded,
  recordGuard,
} from "../record-guard.ts";
import {
  fail,
  lifecycleGrant,
  revokeTable,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("CATALOG_FORBIDDEN", message, "42501");

/** Whether `blocks.catalog.options.listings` is enabled (B10). */
function listingsEnabled(ctx: BlockSqlContext): boolean {
  return ctx.flag("listings", false) && ctx.hasTable("listings");
}

/**
 * Tables, machine actions and public reads for B10 (`catalog_listings`). Public
 * reads use a fixed field allowlist and never return cost, supplier, owner or
 * internal notes.
 */
export function catalogListingsSql(ctx: BlockSqlContext): string {
  if (!listingsEnabled(ctx)) {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const table = ctx.table("listings");
  const tc = ctx.colName("listings", "tenant");
  const manage = ctx.permission("manage", OPERATIONS["catalog.manage"]);

  return `
-- Public catalog listings for variants or serialized assets (B10).
create table if not exists ${table} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  variant_id uuid,
  asset_id uuid,
  offer text not null default 'sale' check (offer in ('sale', 'rent', 'both')),
  status text not null default 'draft' check (status in ('draft', 'published', 'reserved', 'sold', 'archived')),
  price_minor bigint,
  currency text,
  price_on_request boolean not null default false,
  title text not null,
  description text,
  media jsonb not null default '[]'::jsonb,
  published_at timestamptz,
  reserved_at timestamptz,
  sold_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (variant_id is not null or asset_id is not null)
);
alter table ${table} enable row level security;
${revokeTable(table)}
${lifecycleGrant(table)}
create index if not exists bsb_catalog_listings_tenant_status_idx
  on ${table} (${tc}, status, published_at desc);

-- Creates or updates a catalog listing (B10).
create or replace function ${fn("upsert_listing")}(tenant ${ctx.idType}, listing_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${table}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("upsert_listing.tenant", manage)}) then
    ${forbidden("not allowed to manage listings")}
  end if;
  if upsert_listing.listing_id is null then
    insert into ${table} (${tc}, variant_id, asset_id, offer, price_minor, currency, price_on_request, title, description, media)
    values (
      upsert_listing.tenant,
      nullif(attrs ->> 'variantId', '')::uuid,
      nullif(attrs ->> 'assetId', '')::uuid,
      coalesce(attrs ->> 'offer', 'sale'),
      (attrs ->> 'priceMinor')::bigint,
      attrs ->> 'currency',
      coalesce((attrs ->> 'priceOnRequest')::boolean, false),
      attrs ->> 'title',
      attrs ->> 'description',
      coalesce(attrs -> 'media', '[]'::jsonb)
    )
    returning * into v_row;
  else
    ${loadRecordUnguarded(
      `update ${table}
      set offer = coalesce(attrs ->> 'offer', offer),
          price_minor = coalesce((attrs ->> 'priceMinor')::bigint, price_minor),
          currency = coalesce(attrs ->> 'currency', currency),
          price_on_request = coalesce((attrs ->> 'priceOnRequest')::boolean, price_on_request),
          title = coalesce(attrs ->> 'title', title),
          description = coalesce(attrs ->> 'description', description),
          media = coalesce(attrs -> 'media', media),
          updated_at = now()
      where id = upsert_listing.listing_id and ${tc} = upsert_listing.tenant
      returning * into v_row;`,
      fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
      "organization argument",
      4,
    )}
  end if;
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("upsert_listing")}(${ctx.idType}, uuid, jsonb)`)}

-- Publishes a draft listing and emits listing.published (B10).
create or replace function ${fn("publish_listing")}(listing_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${table}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${table} where id = publish_listing.listing_id for update;`,
    fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["catalog.read"]),
      write: manage,
      missing: fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
      forbidden: forbidden("not allowed to publish listings"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} set status = 'published', published_at = coalesce(published_at, now()), updated_at = now()
    where id = v_row.id returning * into v_row;
  ${ctx.record({
    type: "listing.published",
    payload: `jsonb_build_object('organizationId', v_row.${tc}, 'id', v_row.id, 'offer', v_row.offer, 'title', v_row.title)`,
    subject: `'listings/' || v_row.id::text`,
    tenant: `v_row.${tc}`,
    key: `'listing.published:' || v_row.id::text`,
    audit: false,
  })}
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("publish_listing")}(uuid)`)}

-- Reserves a published listing and emits listing.reserved (B10).
create or replace function ${fn("reserve_listing")}(listing_id uuid, expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${table}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${table} where id = reserve_listing.listing_id for update;`,
    fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["catalog.read"]),
      write: manage,
      missing: fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
      forbidden: forbidden("not allowed to reserve listings"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} set status = 'reserved', reserved_at = now(), updated_at = now()
    where id = v_row.id returning * into v_row;
  ${ctx.record({
    type: "listing.reserved",
    payload: `jsonb_build_object('organizationId', v_row.${tc}, 'id', v_row.id, 'offer', v_row.offer, 'title', v_row.title)`,
    subject: `'listings/' || v_row.id::text`,
    tenant: `v_row.${tc}`,
    key: `'listing.reserved:' || v_row.id::text`,
    audit: false,
  })}
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("reserve_listing")}(uuid, timestamptz)`)}

-- Marks a listing sold and emits listing.sold (B10).
create or replace function ${fn("sell_listing")}(listing_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${table}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${table} where id = sell_listing.listing_id for update;`,
    fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["catalog.read"]),
      write: manage,
      missing: fail("CATALOG_LISTING_NOT_FOUND", "listing not found", "P0002"),
      forbidden: forbidden("not allowed to sell listings"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} set status = 'sold', sold_at = now(), updated_at = now()
    where id = v_row.id returning * into v_row;
  ${ctx.record({
    type: "listing.sold",
    payload: `jsonb_build_object('organizationId', v_row.${tc}, 'id', v_row.id, 'offer', v_row.offer, 'title', v_row.title)`,
    subject: `'listings/' || v_row.id::text`,
    tenant: `v_row.${tc}`,
    key: `'listing.sold:' || v_row.id::text`,
    audit: false,
  })}
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("sell_listing")}(uuid)`)}

-- Public listing feed with a fixed field allowlist: never exposes cost, supplier, owner or notes (B10).
create or replace function ${fn("public_listings")}(tenant ${ctx.idType}, offer text default null, max_rows integer default 50)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', l.id,
    'variantId', l.variant_id,
    'assetId', l.asset_id,
    'offer', l.offer,
    'status', l.status,
    'priceMinor', case when l.price_on_request then null else l.price_minor end,
    'currency', case when l.price_on_request then null else l.currency end,
    'priceOnRequest', l.price_on_request,
    'title', l.title,
    'description', l.description,
    'media', l.media,
    'publishedAt', l.published_at
  ) order by l.published_at desc), '[]'::jsonb)
  from (
    select * from ${table}
    where ${tc} = public_listings.tenant
      and status = 'published'
      and (public_listings.offer is null or offer = public_listings.offer or offer = 'both')
    order by published_at desc
    limit least(greatest(coalesce(public_listings.max_rows, 50), 1), 200)
  ) l;
$$;
grant execute on function ${fn("public_listings")}(${ctx.idType}, text, integer) to anon, authenticated, service_role;

-- Public single listing read with the same fixed field allowlist (B10).
create or replace function ${fn("public_listing")}(listing_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', l.id,
    'variantId', l.variant_id,
    'assetId', l.asset_id,
    'offer', l.offer,
    'status', l.status,
    'priceMinor', case when l.price_on_request then null else l.price_minor end,
    'currency', case when l.price_on_request then null else l.currency end,
    'priceOnRequest', l.price_on_request,
    'title', l.title,
    'description', l.description,
    'media', l.media,
    'publishedAt', l.published_at
  )
  from ${table} l
  where l.id = public_listing.listing_id
    and l.status = 'published';
$$;
grant execute on function ${fn("public_listing")}(uuid) to anon, authenticated, service_role;
`;
}

/** Contract entries for B10 catalog listings functions. */
export function catalogListingsContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!listingsEnabled(ctx)) {
    return [];
  }

  return [
    {
      name: "upsert_listing",
      args: ["{id}", "uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "publish_listing", args: ["uuid"], returns: "jsonb" },
    {
      name: "reserve_listing",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "sell_listing", args: ["uuid"], returns: "jsonb" },
    {
      name: "public_listings",
      args: ["{id}", "text", "integer"],
      returns: "jsonb",
    },
    { name: "public_listing", args: ["uuid"], returns: "jsonb" },
  ];
}
