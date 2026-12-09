import type { BlockSqlContext } from "../context.ts";
import type { ImportTargetContribution } from "../contributions.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { fail, serviceGrant } from "../shared.ts";
import { columns, locationsOf } from "./inventory-stock.ts";

/** An import target names its functions as `schema.function`, without quotes. */
const plain = (qualified: string): string => qualified.replaceAll('"', "");

/**
 * The import target of the `stock_serial` entity (ADR 1294): the serial number
 * registry as the source system had it, without moving stock. Only a movement
 * puts a serial in stock, takes it out or moves it between bins and lots,
 * because the level, its bin and lot buckets and the ledger follow the
 * movement. So the target writes history rows (`out`, `scrapped`) for lookup
 * and warranty, and checks that an `in_stock` row matches a serial that a
 * movement, opening stock or a count already put in stock.
 */
export function serialImportFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  if (!ctx.hasTable("serials")) {
    return "";
  }

  const { fn } = names;
  // Security invoker: only service_role may call these, and the import run
  // already checked the caller.
  const serials = ctx.table("serials");
  const items = ctx.table("items");
  const lots = ctx.table("lots");
  const bins = ctx.table("bins");
  const loc = locationsOf(ctx);
  const l = loc.col;
  const s = columns(ctx, "serials");
  const i = columns(ctx, "items");
  const lt = columns(ctx, "lots");
  const b = columns(ctx, "bins");
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");

  return `
-- The import target of the stock_serial entity: item.data is { variantId or
-- sku, serial, status? (in_stock, out or scrapped; in_stock by default),
-- locationId or location (a code), binId or bin (a code)?, lotId or lot (a
-- code)?, lotExpiresOn? }. It moves no stock. An out or scrapped row is
-- history: it is written with its lot and without a location or bin, as a
-- movement leaves it. An in_stock row is a check: the serial must already be in
-- stock at that variant and location, and a bin or lot it names must be the
-- serial's own; it then answers unchanged. Opening stock or a count puts
-- serials in stock, and must come first.
create or replace function ${fn("import_stock_serial")}(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := (import_stock_serial.item ->> 'tenant')::${ctx.idType};
  v_data jsonb := import_stock_serial.item -> 'data';
  v_serial text := btrim(coalesce(v_data ->> 'serial', ''));
  v_status text := coalesce(nullif(v_data ->> 'status', ''), 'in_stock');
  v_variant uuid;
  v_location uuid;
  v_bin uuid;
  v_lot uuid;
  v_expires date;
  v_row record;
  v_subject uuid;
  v_subject_variant uuid;
  v_id uuid;
  v_updated timestamptz;
begin
  begin
    v_variant := nullif(v_data ->> 'variantId', '')::uuid;
    v_location := nullif(v_data ->> 'locationId', '')::uuid;
    v_bin := nullif(v_data ->> 'binId', '')::uuid;
    v_lot := nullif(v_data ->> 'lotId', '')::uuid;
    v_expires := nullif(v_data ->> 'lotExpiresOn', '')::date;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    ${fail("IMPORT_ITEM_INVALID", "ids are uuids and lotExpiresOn is a date", "22023")}
  end;
  if length(v_serial) not between 1 and 100 then
    ${fail("IMPORT_ITEM_INVALID", "a serial number is 1 to 100 characters", "22023")}
  end if;
  if v_status not in ('in_stock', 'out', 'scrapped') then
    ${fail("IMPORT_ITEM_INVALID", "status is in_stock, out or scrapped", "22023")}
  end if;
  if v_variant is null then
    select y.${v("id")} into v_variant from ${catalog.table("variants")} y where y.${v("tenant")} = v_tenant and y.${v("sku")} = v_data ->> 'sku';
  end if;
  if v_variant is null or not exists (select 1 from ${catalog.table("variants")} y where y.${v("id")} = v_variant and y.${v("tenant")} = v_tenant) then
    ${fail("IMPORT_ITEM_INVALID", "the serial's variant isn't in this organization", "22023")}
  end if;
  if coalesce((select x.${i("tracking")} from ${items} x where x.${i("variant")} = v_variant), 'none') <> 'serial' then
    ${fail("IMPORT_ITEM_INVALID", "the variant doesn't track serial numbers", "22023")}
  end if;
  if v_lot is not null and not exists (select 1 from ${lots} x where x.${lt("id")} = v_lot and x.${lt("variant")} = v_variant) then
    ${fail("IMPORT_ITEM_INVALID", "the lot isn't a lot of this variant", "22023")}
  end if;

  if import_stock_serial.subject_id is not null then
    select x.${s("id")}, x.${s("variant")} into v_subject, v_subject_variant
    from ${serials} x where x.${s("id")} = import_stock_serial.subject_id::uuid and x.${s("tenant")} = v_tenant;
    if v_subject is not null and v_subject_variant <> v_variant then
      ${fail("IMPORT_ITEM_INVALID", "a serial keeps its variant; import the other variant's serial under its own key", "22023")}
    end if;
  end if;

  select x.${s("id")} as id, x.${s("status")} as status, x.${s("location")} as location, x.${s("bin")} as bin,
    x.${s("lot")} as lot, x.${s("updatedAt")} as updated_at
  into v_row from ${serials} x
  where x.${s("variant")} = v_variant and x.${s("serial")} = v_serial for update;
  if v_row.id is not null and v_subject is not null and v_row.id <> v_subject then
    ${fail("IMPORT_SERIAL_TAKEN", "another serial row of this variant already has this serial number", "23505")}
  end if;

  if v_status = 'in_stock' then
    if v_location is null then
      select x.${l("id")} into v_location from ${loc.table} x where x.${l("tenant")} = v_tenant and x.${l("code")} = v_data ->> 'location';
    elsif not exists (select 1 from ${loc.table} x where x.${l("id")} = v_location and x.${l("tenant")} = v_tenant) then
      v_location := null;
    end if;
    if v_location is null then
      ${fail("IMPORT_ITEM_INVALID", "an in-stock serial names a location of this organization", "22023")}
    end if;
    if v_row.id is null or v_row.status <> 'in_stock' or v_row.location is distinct from v_location then
      ${fail("IMPORT_SERIAL_NOT_IN_STOCK", "the serial isn't in stock at this location; import opening stock or a count first, which puts it there", "P0002")}
    end if;
    if v_bin is null and nullif(v_data ->> 'bin', '') is not null then
      select x.${b("id")} into v_bin from ${bins} x where x.${b("location")} = v_location and x.${b("code")} = v_data ->> 'bin';
      v_bin := coalesce(v_bin, '00000000-0000-0000-0000-000000000000'::uuid);
    end if;
    if v_lot is null and nullif(v_data ->> 'lot', '') is not null then
      select x.${lt("id")} into v_lot from ${lots} x where x.${lt("variant")} = v_variant and x.${lt("code")} = v_data ->> 'lot';
      v_lot := coalesce(v_lot, '00000000-0000-0000-0000-000000000000'::uuid);
    end if;
    if (v_bin is not null and v_bin is distinct from v_row.bin) or (v_lot is not null and v_lot is distinct from v_row.lot) then
      ${fail("IMPORT_SERIAL_MOVED", "the serial is in stock in another bin or lot; a stock movement or transfer moves it", "55000")}
    end if;
    return jsonb_build_object('subjectId', v_row.id::text, 'updatedAt', v_row.updated_at, 'unchanged', true);
  end if;

  if v_row.status = 'in_stock' then
    ${fail("IMPORT_SERIAL_IN_STOCK", "the serial is in stock; only a stock movement takes it out", "55000")}
  end if;
  if v_lot is null and nullif(v_data ->> 'lot', '') is not null then
    if length(v_data ->> 'lot') > 100 then
      ${fail("IMPORT_ITEM_INVALID", "a lot code is 1 to 100 characters", "22023")}
    end if;
    insert into ${lots} as x (${lt("tenant")}, ${lt("variant")}, ${lt("code")}, ${lt("expiresOn")})
    values (v_tenant, v_variant, v_data ->> 'lot', v_expires)
    on conflict (${lt("variant")}, ${lt("code")}) do update
      set ${lt("expiresOn")} = coalesce(excluded.${lt("expiresOn")}, x.${lt("expiresOn")})
    returning x.${lt("id")} into v_lot;
  end if;
  if v_row.id is not null then
    update ${serials} x set ${s("serial")} = v_serial, ${s("status")} = v_status, ${s("lot")} = coalesce(v_lot, x.${s("lot")}),
      ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.id
    returning x.${s("id")}, x.${s("updatedAt")} into v_id, v_updated;
  elsif v_subject is not null then
    update ${serials} x set ${s("serial")} = v_serial, ${s("status")} = v_status, ${s("lot")} = coalesce(v_lot, x.${s("lot")}),
      ${s("updatedAt")} = now()
    where x.${s("id")} = v_subject and x.${s("status")} <> 'in_stock'
    returning x.${s("id")}, x.${s("updatedAt")} into v_id, v_updated;
    if v_id is null then
      ${fail("IMPORT_SERIAL_IN_STOCK", "the serial is in stock; only a stock movement takes it out", "55000")}
    end if;
  else
    insert into ${serials} as x (${s("tenant")}, ${s("variant")}, ${s("serial")}, ${s("lot")}, ${s("location")}, ${s("bin")}, ${s("status")})
    values (v_tenant, v_variant, v_serial, v_lot, null, null, v_status)
    returning x.${s("id")}, x.${s("updatedAt")} into v_id, v_updated;
  end if;
  return jsonb_build_object('subjectId', v_id::text, 'updatedAt', v_updated);
end;
$$;
${serviceGrant(`${fn("import_stock_serial")}(uuid, jsonb, text)`)}

create or replace function ${fn("stock_serial_updated_at")}(subject_id text)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select x.${s("updatedAt")} from ${serials} x where x.${s("id")} = $1::uuid
$$;
${serviceGrant(`${fn("stock_serial_updated_at")}(text)`)}
`;
}

/** What `contributes.imports` adds for serial numbers. */
export function serialImportTargets(
  own: BlockSqlContext,
): readonly ImportTargetContribution[] {
  if (!own.hasTable("serials")) {
    return [];
  }

  return [
    {
      entity: "stock_serial",
      // Opening stock or a count puts serials in stock, so it goes first.
      dependsOn: ["stock_count"],
      subjectType: "stock_serial",
      write: plain(own.fn("import_stock_serial")),
      updatedAt: plain(own.fn("stock_serial_updated_at")),
    },
  ];
}
