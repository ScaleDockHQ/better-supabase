import type { BlockSqlContext } from "../context.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, lockTable, SERVICE_CALLER, userGrant } from "../shared.ts";

/** What a vehicle report is for: an APK inspection or an OKR registration. */
const VEHICLE_REPORT_KINDS = ["apk", "okr"] as const;

/** Whether a vehicle report reached the registry. */
const VEHICLE_REPORT_STATUSES = ["pending", "reported", "rejected"] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/**
 * Whether the module keeps vehicles: `tables.vehicles` and
 * `tables.vehicleReports` are not mapped to `null`. Reports go with vehicles,
 * so mapping only the reports to `null` is refused.
 */
export function hasVehicles(ctx: BlockSqlContext): boolean {
  const vehicles = ctx.hasTable("vehicles");

  if (vehicles && !ctx.hasTable("vehicleReports")) {
    throw new TypeError(
      "blocks.assets.tables.vehicleReports can be null only with tables.vehicles null",
    );
  }

  return vehicles;
}

/**
 * Vehicles: the registration data of an asset that is a vehicle, found by its
 * plate, and the APK and OKR reports that go to the vehicle registry.
 */
export function vehiclesSql(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom" || !hasVehicles(ctx)) {
    return "";
  }

  const assets = ctx.table("assets");
  const assetId = ctx.col("assets", "id");
  const assetTenant = ctx.col("assets", "tenant");
  const vehicles = `${ctx.schema}.${ctx.tableName("vehicles").name}`;
  const reports = `${ctx.schema}.${ctx.tableName("vehicleReports").name}`;
  const v = (column: string): string => ctx.col("vehicles", column);
  const r = (column: string): string => ctx.col("vehicleReports", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const read = ctx.permission("read", "assets.read");
  const manage = ctx.permission("manage", "assets.manage");

  const allowed = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("ASSETS_FORBIDDEN", message);

  const invalid = (message: string): string =>
    fail("ASSETS_VEHICLE_INVALID", message, "22023");

  const index = (table: string, suffix: string): string =>
    ctx.naming.rename(`${ctx.tableName(table).name}_${suffix}`);

  const policy = (table: string, tenant: string): string =>
    renderPolicy(
      makePolicy({
        table: `${ctx.schema}.${ctx.tableName(table).name}`,
        name: ctx.naming.rename(`bsb_${ctx.tableName(table).name}_read`),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, read),
      }),
      { target: `${ctx.schema}.${ctx.tableName(table).name}` },
    );

  const vehicleJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${v("id")}, 'organizationId', ${alias}.${v("tenant")}, 'assetId', ${alias}.${v("asset")},
    'plate', ${alias}.${v("plate")}, 'make', ${alias}.${v("make")}, 'model', ${alias}.${v("model")}, 'colour', ${alias}.${v("colour")},
    'vin', ${alias}.${v("vin")}, 'firstRegisteredOn', ${alias}.${v("firstRegisteredOn")}, 'apkExpiresOn', ${alias}.${v("apkExpiresOn")},
    'syncedAt', ${alias}.${v("syncedAt")}, 'updatedAt', ${alias}.${v("updatedAt")})`;

  const reportJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${r("id")}, 'organizationId', ${alias}.${r("tenant")}, 'assetId', ${alias}.${r("asset")},
    'kind', ${alias}.${r("kind")}, 'performedOn', ${alias}.${r("performedOn")}, 'status', ${alias}.${r("status")},
    'reference', ${alias}.${r("reference")}, 'message', ${alias}.${r("message")}, 'reportedAt', ${alias}.${r("reportedAt")},
    'createdAt', ${alias}.${r("createdAt")}, 'updatedAt', ${alias}.${r("updatedAt")})`;

  return `
-- The registration of an asset that is a vehicle: its plate (upper case, no
-- dashes), make, model, colour and the date its APK runs out. The vehicle
-- registry port fills it. One row per asset and one per plate.
create table if not exists ${vehicles} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("tenant")} ${idType} not null,
  ${v("asset")} uuid not null references ${assets} (${assetId}) on delete cascade,
  ${v("plate")} text not null check (${v("plate")} ~ '^[A-Z0-9]{1,8}$'),
  ${v("make")} text check (${v("make")} is null or char_length(${v("make")}) between 1 and 100),
  ${v("model")} text check (${v("model")} is null or char_length(${v("model")}) between 1 and 100),
  ${v("colour")} text check (${v("colour")} is null or char_length(${v("colour")}) between 1 and 60),
  ${v("vin")} text check (${v("vin")} is null or char_length(${v("vin")}) between 1 and 40),
  ${v("firstRegisteredOn")} date,
  ${v("apkExpiresOn")} date,
  ${v("syncedAt")} timestamptz,
  ${v("createdAt")} timestamptz not null default now(),
  ${v("updatedAt")} timestamptz not null default now(),
  unique (${v("tenant")}, ${v("plate")}),
  unique (${v("asset")})
);
create index if not exists ${index("vehicles", "apk_idx")} on ${vehicles} (${v("tenant")}, ${v("apkExpiresOn")}) where ${v("apkExpiresOn")} is not null;${
    ctx.owns("vehicles")
      ? ""
      : `\ncreate unique index if not exists ${index("vehicles", "asset_key")} on ${vehicles} (${v("asset")});`
  }
${lockTable(vehicles, { read: true })}
${policy("vehicles", v("tenant"))}

-- An APK inspection the garage did or an OKR registration it has to make, and
-- whether it was reported to the registry yet: pending until a provider
-- accepts it (reported) or refuses it (rejected). The pending rows are the
-- APKs not yet reported.
create table if not exists ${reports} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${idType} not null,
  ${r("asset")} uuid not null references ${assets} (${assetId}) on delete cascade,
  ${r("kind")} text not null check (${r("kind")} in (${list(VEHICLE_REPORT_KINDS)})),
  ${r("performedOn")} date not null,
  ${r("status")} text not null default 'pending' check (${r("status")} in (${list(VEHICLE_REPORT_STATUSES)})),
  ${r("reference")} text check (${r("reference")} is null or char_length(${r("reference")}) between 1 and 120),
  ${r("message")} text check (${r("message")} is null or char_length(${r("message")}) between 1 and 1000),
  ${r("reportedAt")} timestamptz,
  ${r("createdBy")} uuid,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  check ((${r("status")} = 'reported') = (${r("reportedAt")} is not null)),
  unique (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("performedOn")})
);
create index if not exists ${index("vehicleReports", "status_idx")} on ${reports} (${r("tenant")}, ${r("status")}, ${r("performedOn")});
create index if not exists ${index("vehicleReports", "asset_idx")} on ${reports} (${r("asset")});${
    ctx.owns("vehicleReports")
      ? ""
      : `\ncreate unique index if not exists ${index("vehicleReports", "report_key")} on ${reports} (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("performedOn")});`
  }
${lockTable(reports, { read: true })}
${policy("vehicleReports", r("tenant"))}

-- Registers a vehicle for an asset, or refreshes it: input is { assetId,
-- plate, make, model, colour, vin, firstRegisteredOn, apkExpiresOn, syncedAt }
-- with the dates as YYYY-MM-DD. The plate is upper-cased and stripped of
-- dashes and spaces. Needs assets.manage.
create or replace function ${fn("save_asset_vehicle")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_in jsonb := save_asset_vehicle.input;
  v_asset uuid;
  v_plate text;
  v_row ${vehicles};
begin
  if not ${allowed("save_asset_vehicle.tenant", manage)} then
    ${forbidden("not allowed to manage assets")}
  end if;
  if jsonb_typeof(v_in) is distinct from 'object' then
    ${invalid("input must be an object")}
  end if;
  begin
    v_asset := (v_in ->> 'assetId')::uuid;
    v_plate := upper(regexp_replace(coalesce(v_in ->> 'plate', ''), '[\\s-]', '', 'g'));
    perform (v_in ->> 'firstRegisteredOn')::date, (v_in ->> 'apkExpiresOn')::date, (v_in ->> 'syncedAt')::timestamptz;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    ${invalid("assetId is a uuid, the dates are YYYY-MM-DD and syncedAt a timestamp")}
  end;
  if v_asset is null or v_plate !~ '^[A-Z0-9]{1,8}$' then
    ${invalid("a vehicle needs an assetId and a plate of 1 to 8 letters and digits")}
  end if;
  if not exists (select 1 from ${assets} a where a.${assetId} = v_asset and a.${assetTenant} = save_asset_vehicle.tenant) then
    ${fail("ASSETS_NOT_FOUND", "no such asset", "P0002")}
  end if;
  begin
    insert into ${vehicles} (${v("tenant")}, ${v("asset")}, ${v("plate")}, ${v("make")}, ${v("model")}, ${v("colour")}, ${v("vin")}, ${v("firstRegisteredOn")}, ${v("apkExpiresOn")}, ${v("syncedAt")})
    values (save_asset_vehicle.tenant, v_asset, v_plate, nullif(btrim(v_in ->> 'make'), ''), nullif(btrim(v_in ->> 'model'), ''),
      nullif(btrim(v_in ->> 'colour'), ''), nullif(btrim(v_in ->> 'vin'), ''), (v_in ->> 'firstRegisteredOn')::date,
      (v_in ->> 'apkExpiresOn')::date, (v_in ->> 'syncedAt')::timestamptz)
    on conflict (${v("asset")}) do update set
      ${v("plate")} = excluded.${v("plate")},
      ${v("make")} = case when v_in ? 'make' then excluded.${v("make")} else ${vehicles}.${v("make")} end,
      ${v("model")} = case when v_in ? 'model' then excluded.${v("model")} else ${vehicles}.${v("model")} end,
      ${v("colour")} = case when v_in ? 'colour' then excluded.${v("colour")} else ${vehicles}.${v("colour")} end,
      ${v("vin")} = case when v_in ? 'vin' then excluded.${v("vin")} else ${vehicles}.${v("vin")} end,
      ${v("firstRegisteredOn")} = case when v_in ? 'firstRegisteredOn' then excluded.${v("firstRegisteredOn")} else ${vehicles}.${v("firstRegisteredOn")} end,
      ${v("apkExpiresOn")} = case when v_in ? 'apkExpiresOn' then excluded.${v("apkExpiresOn")} else ${vehicles}.${v("apkExpiresOn")} end,
      ${v("syncedAt")} = case when v_in ? 'syncedAt' then excluded.${v("syncedAt")} else ${vehicles}.${v("syncedAt")} end,
      ${v("updatedAt")} = now()
    where ${vehicles}.${v("tenant")} = save_asset_vehicle.tenant
    returning * into v_row;
  exception when unique_violation then
    ${fail("ASSETS_VEHICLE_PLATE_TAKEN", "another vehicle of this organization has this plate", "23505")}
  end;
  if v_row.${v("id")} is null then
    ${fail("ASSETS_NOT_FOUND", "no such asset", "P0002")}
  end if;
  return ${vehicleJson("v_row")};
end;
$$;
${userGrant(`${fn("save_asset_vehicle")}(${idType}, jsonb)`)}

-- The vehicle with a plate (in any notation), or null. Needs assets.read.
create or replace function ${fn("get_asset_vehicle")}(tenant ${idType}, plate text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${vehicles};
begin
  if not ${allowed("get_asset_vehicle.tenant", read)} then
    ${forbidden("not allowed to read assets")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${vehicles} x
  where x.${v("tenant")} = get_asset_vehicle.tenant
    and x.${v("plate")} = upper(regexp_replace(coalesce(get_asset_vehicle.plate, ''), '[\\s-]', '', 'g'));`,
    "return null;",
    "organization argument",
  )}
  return ${vehicleJson("v_row")};
end;
$$;
${userGrant(`${fn("get_asset_vehicle")}(${idType}, text)`)}

-- The vehicles of an organization by plate. filters may hold apkBefore (a
-- date): only the vehicles whose APK runs out before it. Needs assets.read.
create or replace function ${fn("list_asset_vehicles")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_asset_vehicles.filters, '{}'::jsonb);
begin
  if not ${allowed("list_asset_vehicles.tenant", read)} then
    ${forbidden("not allowed to read assets")}
  end if;
  begin
    return coalesce((
      select jsonb_agg(${vehicleJson("x")} order by x.${v("plate")}, x.${v("id")})
      from ${vehicles} x
      where x.${v("tenant")} = list_asset_vehicles.tenant
        and (v_filters ->> 'apkBefore' is null or x.${v("apkExpiresOn")} < (v_filters ->> 'apkBefore')::date)
    ), '[]'::jsonb);
  exception when invalid_datetime_format or datetime_field_overflow then
    ${invalid("apkBefore is a date, YYYY-MM-DD")}
  end;
end;
$$;
${userGrant(`${fn("list_asset_vehicles")}(${idType}, jsonb)`)}

-- Records an APK inspection or an OKR registration of an asset, and the state
-- of its report to the registry: input is { assetId, kind (apk or okr),
-- performedOn, status (pending, reported or rejected; pending by default),
-- reference, message, reportedAt, apkExpiresOn }. The same asset, kind and
-- date update one row. A reported APK with apkExpiresOn moves the vehicle's
-- expiry date. Needs assets.manage.
create or replace function ${fn("record_vehicle_report")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_in jsonb := record_vehicle_report.input;
  v_asset uuid;
  v_kind text;
  v_on date;
  v_status text;
  v_row ${reports};
begin
  if not ${allowed("record_vehicle_report.tenant", manage)} then
    ${forbidden("not allowed to manage assets")}
  end if;
  if jsonb_typeof(v_in) is distinct from 'object' then
    ${invalid("input must be an object")}
  end if;
  begin
    v_asset := (v_in ->> 'assetId')::uuid;
    v_kind := v_in ->> 'kind';
    v_on := (v_in ->> 'performedOn')::date;
    v_status := coalesce(v_in ->> 'status', 'pending');
    perform (v_in ->> 'reportedAt')::timestamptz, (v_in ->> 'apkExpiresOn')::date;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    ${invalid("assetId is a uuid, performedOn and apkExpiresOn are YYYY-MM-DD and reportedAt a timestamp")}
  end;
  if v_asset is null or v_on is null or v_kind is null or v_kind not in (${list(VEHICLE_REPORT_KINDS)})
      or v_status not in (${list(VEHICLE_REPORT_STATUSES)}) then
    ${invalid("a report needs an assetId, a kind (apk or okr), a performedOn and a status of pending, reported or rejected")}
  end if;
  if not exists (select 1 from ${assets} a where a.${assetId} = v_asset and a.${assetTenant} = record_vehicle_report.tenant) then
    ${fail("ASSETS_NOT_FOUND", "no such asset", "P0002")}
  end if;
  begin
    insert into ${reports} (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("performedOn")}, ${r("status")}, ${r("reference")}, ${r("message")}, ${r("reportedAt")}, ${r("createdBy")})
    values (record_vehicle_report.tenant, v_asset, v_kind, v_on, v_status, nullif(btrim(v_in ->> 'reference'), ''), nullif(btrim(v_in ->> 'message'), ''),
      case when v_status = 'reported' then coalesce((v_in ->> 'reportedAt')::timestamptz, now()) end, auth.uid())
    on conflict (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("performedOn")}) do update set
      ${r("status")} = excluded.${r("status")},
      ${r("reference")} = coalesce(excluded.${r("reference")}, ${reports}.${r("reference")}),
      ${r("message")} = excluded.${r("message")},
      ${r("reportedAt")} = excluded.${r("reportedAt")},
      ${r("updatedAt")} = now()
    returning * into v_row;
  exception when check_violation then
    ${invalid("a reference is 1 to 120 characters and a message 1 to 1000")}
  end;
  if v_kind = 'apk' and v_status = 'reported' and (v_in ->> 'apkExpiresOn') is not null then
    update ${vehicles} x set ${v("apkExpiresOn")} = (v_in ->> 'apkExpiresOn')::date, ${v("updatedAt")} = now()
    where x.${v("asset")} = v_asset and x.${v("tenant")} = record_vehicle_report.tenant;
  end if;
  return ${reportJson("v_row")};
end;
$$;
${userGrant(`${fn("record_vehicle_report")}(${idType}, jsonb)`)}

-- The reports of an organization, oldest inspection first. filters may hold
-- status, kind and assetId. The pending ones are the APKs not yet reported.
-- Needs assets.read.
create or replace function ${fn("list_vehicle_reports")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_vehicle_reports.filters, '{}'::jsonb);
begin
  if not ${allowed("list_vehicle_reports.tenant", read)} then
    ${forbidden("not allowed to read assets")}
  end if;
  begin
    return coalesce((
      select jsonb_agg(${reportJson("x")} order by x.${r("performedOn")}, x.${r("id")})
      from ${reports} x
      where x.${r("tenant")} = list_vehicle_reports.tenant
        and (v_filters ->> 'status' is null or x.${r("status")} = v_filters ->> 'status')
        and (v_filters ->> 'kind' is null or x.${r("kind")} = v_filters ->> 'kind')
        and (v_filters ->> 'assetId' is null or x.${r("asset")} = (v_filters ->> 'assetId')::uuid)
    ), '[]'::jsonb);
  exception when invalid_text_representation then
    ${invalid("assetId is a uuid")}
  end;
end;
$$;
${userGrant(`${fn("list_vehicle_reports")}(${idType}, jsonb)`)}
`;
}
