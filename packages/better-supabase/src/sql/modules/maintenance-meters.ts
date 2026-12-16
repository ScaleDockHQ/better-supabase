import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { MaintenanceSql } from "./maintenance-sql.ts";

import { sqlString } from "../../core/template.ts";
import { getFunction } from "../get-template.ts";
import {
  filterAny,
  filterFlag,
  listBody,
  listDeclare,
  pageFunction,
} from "../list-template.ts";
import {
  conflict,
  fail,
  serviceGrant,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import { maintenanceSql } from "./maintenance-sql.ts";

/** The order of a meter's readings, oldest first. */
const seriesOrder = (q: MaintenanceSql, row: string, dir = ""): string =>
  `${row}.${q.r("readAt")}${dir}, coalesce(${row}.${q.r("createdAt")}, '-infinity'::timestamptz)${dir}, ${row}.${q.r("value")}${dir}`;

/** The functions a meter with a reading history adds to the contract. */
export function meterHistoryContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  const q = maintenanceSql(ctx);

  return [
    ...(q.history
      ? [
          {
            name: "correct_meter_reading",
            args: ["uuid", "numeric", "text"],
            returns: "jsonb",
          },
          {
            name: "replace_maintenance_meter",
            args: ["uuid", "text", "numeric", "numeric", "timestamptz"],
            returns: "jsonb",
          },
          {
            name: "list_meter_readings",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(q.follows
      ? [
          {
            name: "follow_asset_readings",
            args: ["uuid", "text"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}

/**
 * What the meter functions share: recomputing a meter from its readings,
 * checking that a reading fits between its neighbours, and the trigger that
 * copies an asset's own readings to the meter that follows them.
 */
export function maintenanceMeterHelpers(ctx: BlockSqlContext): string {
  const q = maintenanceSql(ctx);

  if (!q.history) {
    return "";
  }

  const { fn, m, p, r, meters, plans, readings } = q;

  return `
-- Sets a meter from its readings: the latest one, and in carried what earlier
-- meters counted. A reading below the one before it starts a new meter, as
-- does one marked replaced. A plan done at a reading that was too high counts
-- from the corrected total.
create or replace function ${fn("refresh_maintenance_meter")}(meter_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  with series as (
    select x.${r("value")} as value, x.${r("readAt")} as read_at, x.${r("replaced")} as replaced,
      lag(x.${r("value")}) over w as previous, row_number() over w as n
    from ${readings} x
    where x.${r("meter")} = refresh_maintenance_meter.meter_id and x.${r("voidedAt")} is null
    window w as (order by ${seriesOrder(q, "x")})
  ), latest as (
    select s.value, s.read_at from series s order by s.n desc limit 1
  ), moved as (
    update ${meters} z set
      ${m("reading")} = coalesce((select l.value from latest l), 0),
      ${m("readAt")} = (select l.read_at from latest l),
      ${m("carried")} = coalesce((
        select sum(s.previous - s.value) from series s
        where s.previous is not null and (s.replaced or s.value < s.previous)
      ), 0)
    where z.${m("id")} = refresh_maintenance_meter.meter_id
    returning z.${m("id")} as id, z.${m("reading")} + z.${m("carried")} as total
  )
  update ${plans} x set ${p("lastDoneValue")} = v.total
  from moved v
  where x.${p("meter")} = v.id and x.${p("lastDoneValue")} > v.total;
$$;
${serviceGrant(`${fn("refresh_maintenance_meter")}(uuid)`)}

-- Raises unless a reading fits its place in the series: not below the reading
-- before it and not above the one after it on the same meter.
create or replace function ${fn("check_meter_reading")}(meter_id uuid, value numeric, read_at timestamptz, recorded_at timestamptz)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_previous numeric;
  v_next numeric;
begin
  select x.${r("value")} into v_previous from ${readings} x
  where x.${r("meter")} = check_meter_reading.meter_id and x.${r("voidedAt")} is null
    and (x.${r("readAt")}, coalesce(x.${r("createdAt")}, '-infinity'::timestamptz)) < (check_meter_reading.read_at, check_meter_reading.recorded_at)
  order by ${seriesOrder(q, "x", " desc")}
  limit 1;
  if check_meter_reading.value < v_previous then
    ${q.invalid("a reading is not below the previous one; correct that reading or replace the meter")}
  end if;
  -- A lower reading after this one belongs to the next meter.
  select x.${r("value")} into v_next from ${readings} x
  where x.${r("meter")} = check_meter_reading.meter_id and x.${r("voidedAt")} is null and not x.${r("replaced")}
    and (x.${r("readAt")}, coalesce(x.${r("createdAt")}, '-infinity'::timestamptz)) > (check_meter_reading.read_at, check_meter_reading.recorded_at)
    and not exists (
      select 1 from ${readings} y
      where y.${r("meter")} = x.${r("meter")} and y.${r("voidedAt")} is null and y.${r("replaced")}
        and y.${r("readAt")} <= x.${r("readAt")}
        and (y.${r("readAt")}, coalesce(y.${r("createdAt")}, '-infinity'::timestamptz)) > (check_meter_reading.read_at, check_meter_reading.recorded_at)
    )
  order by ${seriesOrder(q, "x")}
  limit 1;
  if check_meter_reading.value > v_next and v_next >= coalesce(v_previous, 0) then
    ${q.invalid("a reading is not above the next one")}
  end if;
end;
$$;
${serviceGrant(`${fn("check_meter_reading")}(uuid, numeric, timestamptz, timestamptz)`)}
${q.follows ? assetReadingTrigger(ctx, q) : ""}`;
}

/** Copies an asset's own readings to the meter that follows them. */
function assetReadingTrigger(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, r, meters, readings } = q;
  const assets = ctx.of("assets");
  const a = (column: string): string => assets.col("assets", column);
  const g = (column: string): string => assets.col("meterReadings", column);
  const source = assets.table("meterReadings");
  const trigger = ctx.naming.rename("bsb_maintenance_asset_reading");

  return `
-- Copies a reading of an asset, from an import or your own code, to the meter
-- that follows its unit, so a plan counts from the same readings. Deleting an
-- asset keeps the meter's history.
create or replace function ${fn("maintenance_asset_reading")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_meter ${meters};
  v_row ${readings};
begin
  if tg_op = 'INSERT' then
    select * into v_meter from ${meters} x
    where x.${m("asset")} = new.${g("asset")} and x.${m("assetUnit")} = new.${g("unit")} and x.${m("tenant")} = new.${g("tenant")}
    for update;
    if not found or new.${g("value")} < 0
        or exists (select 1 from ${readings} x where x.${r("assetReading")} = new.${g("id")}) then
      return null;
    end if;
    insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")}, ${r("reason")}, ${r("assetReading")})
    values (v_meter.${m("tenant")}, v_meter.${m("id")}, new.${g("value")}, new.${g("readAt")}, auth.uid(), new.${g("reason")}, new.${g("id")});
    if new.${g("value")} >= v_meter.${m("reading")} and new.${g("readAt")} >= coalesce(v_meter.${m("readAt")}, '-infinity'::timestamptz) then
      update ${meters} x set ${m("reading")} = new.${g("value")}, ${m("readAt")} = new.${g("readAt")}
      where x.${m("id")} = v_meter.${m("id")};
    else
      perform ${fn("refresh_maintenance_meter")}(v_meter.${m("id")});
    end if;
    if not ${ctx.importing()} then
      ${ctx.record({
        type: "maintenance_meter_reading.recorded",
        payload: `jsonb_build_object('organizationId', v_meter.${m("tenant")}, 'meterId', v_meter.${m("id")}, 'value', new.${g("value")}::text, 'readAt', new.${g("readAt")})`,
        subject: `'maintenance-meters/' || v_meter.${m("id")}::text`,
        tenant: `v_meter.${m("tenant")}`,
        audit: false,
      })}
    end if;
    return null;
  end if;
  for v_row in select * from ${readings} x where x.${r("assetReading")} = old.${g("id")} loop
    if tg_op = 'DELETE' then
      if exists (select 1 from ${assets.table("assets")} x where x.${a("id")} = old.${g("asset")}) then
        delete from ${readings} x where x.${r("id")} = v_row.${r("id")};
      else
        update ${readings} x set ${r("assetReading")} = null where x.${r("id")} = v_row.${r("id")};
        continue;
      end if;
    elsif new.${g("value")} >= 0 and (v_row.${r("value")}, v_row.${r("readAt")}) is distinct from (new.${g("value")}, new.${g("readAt")}) then
      update ${readings} x set ${r("value")} = new.${g("value")}, ${r("readAt")} = new.${g("readAt")}, ${r("reason")} = new.${g("reason")}
      where x.${r("id")} = v_row.${r("id")};
    else
      continue;
    end if;
    perform ${fn("refresh_maintenance_meter")}(v_row.${r("meter")});
  end loop;
  return null;
end;
$$;
${triggerGrant(`${fn("maintenance_asset_reading")}()`)}
drop trigger if exists ${trigger} on ${source};
create trigger ${trigger} after insert or update or delete on ${source}
  for each row execute function ${fn("maintenance_asset_reading")}();

-- Points a meter at the asset's readings in one unit, or at none, and takes
-- over the readings the asset already has. One meter per asset and unit.
create or replace function ${fn("set_meter_asset_unit")}(meter_id uuid, asset_unit text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update ${readings} x set ${r("assetReading")} = null
  where x.${r("meter")} = set_meter_asset_unit.meter_id and x.${r("assetReading")} is not null;
  begin
    update ${meters} x set ${m("assetUnit")} = set_meter_asset_unit.asset_unit
    where x.${m("id")} = set_meter_asset_unit.meter_id;
  exception when unique_violation then
    ${conflict("MAINTENANCE_METER_FOLLOWED", "another meter already follows these readings of the asset")}
  end;
  insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("reason")}, ${r("assetReading")}, ${r("createdAt")})
  select x.${m("tenant")}, x.${m("id")}, s.${g("value")}, s.${g("readAt")}, s.${g("reason")}, s.${g("id")}, s.${g("createdAt")}
  from ${meters} x
  join ${source} s on s.${g("tenant")} = x.${m("tenant")} and s.${g("asset")} = x.${m("asset")} and s.${g("unit")} = x.${m("assetUnit")}
  where x.${m("id")} = set_meter_asset_unit.meter_id and s.${g("value")} >= 0
    and not exists (
      select 1 from ${readings} y
      where y.${r("meter")} = x.${m("id")} and y.${r("voidedAt")} is null
        and y.${r("readAt")} = s.${g("readAt")} and y.${r("value")} = s.${g("value")}
    );
  if found then
    perform ${fn("refresh_maintenance_meter")}(set_meter_asset_unit.meter_id);
  end if;
end;
$$;
${serviceGrant(`${fn("set_meter_asset_unit")}(uuid, text)`)}
`;
}

/** Writes a reading to the asset as well, for a meter that follows it. */
function writeAssetReading(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
  values: {
    readonly id: string;
    readonly value: string;
    readonly readAt: string;
    readonly reason: string;
  },
): string {
  const { m } = q;
  const assets = ctx.of("assets");
  const g = (column: string): string => assets.col("meterReadings", column);

  return `insert into ${assets.table("meterReadings")} (${g("id")}, ${g("tenant")}, ${g("asset")}, ${g("unit")}, ${g("value")}, ${g("readAt")}, ${g("reason")})
    values (${values.id}, v_row.${m("tenant")}, v_row.${m("asset")}, v_row.${m("assetUnit")}, ${values.value}, ${values.readAt}, ${values.reason});`;
}

function createMeter(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, meters } = q;
  const idType = ctx.idType;
  const name = fn("create_maintenance_meter");

  const follow = q.follows
    ? `
  -- Without asset_unit the meter follows the asset's readings in its own unit,
  -- unless another meter already does.
  v_unit := coalesce(create_maintenance_meter.asset_unit, v_row.${m("unit")});
  if v_row.${m("asset")} is not null and v_unit ~ '^[a-z][a-z0-9_]{0,40}$' and ${assetExists(ctx, `v_row.${m("asset")}`, `v_row.${m("tenant")}`)}
    and (create_maintenance_meter.asset_unit is not null or not exists (
      select 1 from ${meters} x where x.${m("asset")} = v_row.${m("asset")} and x.${m("assetUnit")} = v_unit
    )) then
    perform ${fn("set_meter_asset_unit")}(v_row.${m("id")}, v_unit);
    select * into v_row from ${meters} x where x.${m("id")} = v_row.${m("id")};
  elsif nullif(create_maintenance_meter.asset_unit, '') is not null then
    ${q.invalid("asset_unit needs an asset of this organization and a unit in lower case")}
  end if;`
    : "";

  return `-- Adds a meter, for example hours run or kilometres, optionally on an asset.${
    q.follows
      ? `
-- A meter on an asset follows the asset's own readings in asset_unit (the
-- meter's unit by default, '' for none): it starts from them, and a reading of
-- either one reaches both.`
      : ""
  } Needs maintenance.manage.
${q.follows ? `drop function if exists ${name}(${idType}, text, text, uuid);\n` : ""}create or replace function ${name}(tenant ${idType}, name text, unit text, asset_id uuid default null${q.follows ? ", asset_unit text default null" : ""})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};${q.follows ? "\n  v_unit text;" : ""}
begin
  if not ${q.allowed("create_maintenance_meter.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  begin
    insert into ${meters} (${m("tenant")}, ${m("name")}, ${m("unit")}, ${m("asset")})
    values (create_maintenance_meter.tenant, trim(create_maintenance_meter.name), trim(create_maintenance_meter.unit), create_maintenance_meter.asset_id)
    returning * into v_row;
  exception when check_violation or not_null_violation then
    ${q.invalid("a meter needs a name of 1 to 200 characters and a unit of 1 to 30")}
  end;${follow}
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${name}(${idType}, text, text, uuid${q.follows ? ", text" : ""})`)}
`;
}

function assetExists(ctx: BlockSqlContext, id: string, tenant: string): string {
  const assets = ctx.of("assets");

  return `exists (select 1 from ${assets.table("assets")} s where s.${assets.col("assets", "id")} = ${id} and s.${assets.col("assets", "tenant")} = ${tenant})`;
}

function recordReading(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, r, meters, readings } = q;
  const below = `(v_row.${m("readAt")} is null or v_at >= v_row.${m("readAt")}) and record_meter_reading.value < v_row.${m("reading")}`;

  const check = q.history
    ? `if v_row.${m("readAt")} is not null then
    perform ${fn("check_meter_reading")}(v_row.${m("id")}, record_meter_reading.value, v_at, clock_timestamp());
  elsif record_meter_reading.value < v_row.${m("reading")} then
    ${q.invalid("a reading is not below the previous one")}
  end if;`
    : `if ${below} then
    ${q.invalid("a reading is not below the previous one")}
  end if;`;

  const assetReading = q.follows
    ? `case when v_row.${m("assetUnit")} is not null then gen_random_uuid() end`
    : undefined;

  return `-- Records a reading. A reading never goes below the one before it${q.history ? " nor above\n-- the one after it, and one taken earlier than the latest only adds history.\n-- Correct a wrong reading with correct_meter_reading. The same value at the same\n-- read_at counts once." : ", and\n-- one taken earlier than the latest is kept in the history only."} Needs
-- maintenance.record.
create or replace function ${fn("record_meter_reading")}(meter_id uuid, value numeric, read_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
  v_at timestamptz := coalesce(record_meter_reading.read_at, now());${assetReading === undefined ? "" : "\n  v_asset_reading uuid;"}
begin
  select * into v_row from ${meters} x where x.${m("id")} = record_meter_reading.meter_id for update;
  if not found or not ${q.allowed(`v_row.${m("tenant")}`, q.read)} then
    ${q.meterMissing}
  end if;
  if not ${q.allowed(`v_row.${m("tenant")}`, q.record)} then
    ${q.forbidden("not allowed to record meter readings")}
  end if;
  if record_meter_reading.value is null or record_meter_reading.value < 0 then
    ${q.invalid("a reading is a number of 0 or more")}
  end if;
  -- A device that lost the answer sends the same reading again.
  if record_meter_reading.read_at is not null and exists (
    select 1 from ${readings} r where r.${r("meter")} = v_row.${m("id")} and r.${r("readAt")} = v_at and r.${r("value")} = record_meter_reading.value${q.history ? ` and r.${r("voidedAt")} is null` : ""}
  ) then
    return ${q.meterJson("v_row")};
  end if;
  ${check}${
    assetReading === undefined
      ? ""
      : `
  v_asset_reading := ${assetReading};`
  }
  insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")}${assetReading === undefined ? "" : `, ${r("assetReading")}`})
  values (v_row.${m("tenant")}, v_row.${m("id")}, record_meter_reading.value, v_at, auth.uid()${assetReading === undefined ? "" : ", v_asset_reading"});${
    assetReading === undefined
      ? ""
      : `
  if v_asset_reading is not null then
    ${writeAssetReading(ctx, q, { id: "v_asset_reading", value: "record_meter_reading.value", readAt: "v_at", reason: "null" })}
  end if;`
  }
  if v_row.${m("readAt")} is null or v_at >= v_row.${m("readAt")} then
    update ${meters} x set ${m("reading")} = record_meter_reading.value, ${m("readAt")} = v_at
    where x.${m("id")} = v_row.${m("id")}
    returning * into v_row;
  end if;
  ${ctx.record({
    type: "maintenance_meter_reading.recorded",
    payload: `jsonb_build_object('organizationId', v_row.${m("tenant")}, 'meterId', v_row.${m("id")}, 'value', record_meter_reading.value::text, 'readAt', v_at)`,
    subject: `'maintenance-meters/' || v_row.${m("id")}::text`,
    tenant: `v_row.${m("tenant")}`,
    audit: false,
  })}
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("record_meter_reading")}(uuid, numeric, timestamptz)`)}
`;
}

export function meterFunctions(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
): string {
  const { fn, m, meters } = q;
  const idType = ctx.idType;

  const meterPage = {
    name: "page_maintenance_meters",
    from: meters,
    alias: "x",
    where: [
      `x.${m("tenant")} = page_maintenance_meters.tenant`,
      filterAny("unit", `x.${m("unit")}`),
      filterAny("assetId", `x.${m("asset")}`, "uuid"),
      `(v_search is null or x.${m("name")} ilike v_search)`,
    ],
    keys: [
      { expr: `lower(x.${m("name")})`, dir: "asc", type: "text" },
      { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      name: [
        { expr: `lower(x.${m("name")})`, dir: "asc", type: "text" },
        { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
      ],
      readAt: [
        {
          expr: `coalesce(x.${m("readAt")}, '-infinity'::timestamptz)`,
          dir: "desc",
          type: "timestamptz",
        },
        { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { unit: `x.${m("unit")}`, assetId: `x.${m("asset")}::text` },
    rowJson: q.meterJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: q.invalid,
  } as const;

  return `
${createMeter(ctx, q)}
${recordReading(ctx, q)}
-- The meters of an organization with their latest reading.
create or replace function ${fn("list_maintenance_meters")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${q.allowed("list_maintenance_meters.tenant", q.read)} then
    ${q.forbidden("not allowed to read maintenance")}
  end if;
  return coalesce((
    select jsonb_agg(${q.meterJson("x")} order by x.${m("name")}, x.${m("id")})
    from ${meters} x where x.${m("tenant")} = list_maintenance_meters.tenant
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_maintenance_meters")}(${idType})`)}

-- The meters of an organization as a keyset page, by name unless sort says
-- otherwise (ADR 1077). filters may hold unit and assetId (a value or a
-- list), search, sort (name, readAt), direction, facet, count, limit and
-- after.
${pageFunction({
  name: fn("page_maintenance_meters"),
  idType,
  list: meterPage,
  allowed: q.allowed("page_maintenance_meters.tenant", q.read),
  forbidden: q.forbidden("not allowed to read maintenance"),
  grant: userGrant(`${fn("page_maintenance_meters")}(${idType}, jsonb)`),
})}
-- One meter the caller may read, or null.
${getFunction({
  name: fn("get_maintenance_meter"),
  bare: "get_maintenance_meter",
  arg: "meter_id",
  from: meters,
  idColumn: m("id"),
  tenantColumn: m("tenant"),
  tenantType: idType,
  rowJson: q.meterJson("x"),
  allowed: (tenant) => q.allowed(tenant, q.read),
  forbidden: q.forbidden("not allowed to read maintenance"),
  hide: true,
  grant: userGrant(`${fn("get_maintenance_meter")}(uuid)`),
})}${q.history ? readingFunctions(ctx, q) : ""}`;
}

/** Correcting a reading, replacing a meter and the history that shows both. */
function readingFunctions(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, r, meters, readings } = q;

  const readingMissing = fail(
    "MAINTENANCE_METER_READING_NOT_FOUND",
    "no such meter reading",
    "P0002",
  );

  const reasonCheck = (name: string): string =>
    `if coalesce(length(trim(${name}.reason)), 0) not between 1 and 500 then
    ${q.invalid("a reason of 1 to 500 characters is required")}
  end if;`;

  const audit = (summary: string) => ({
    category: "data" as const,
    targetType: "maintenance_meter",
    recordId: `v_row.${m("id")}::text`,
    targetLabel: `v_row.${m("name")}`,
    summary: sqlString(summary),
  });

  const list = {
    name: "list_meter_readings",
    from: readings,
    alias: "x",
    where: [
      `x.${r("meter")} = list_meter_readings.meter_id`,
      `(${filterFlag("voided")} or x.${r("voidedAt")} is null)`,
    ],
    keys: [
      { expr: `x.${r("readAt")}`, dir: "desc", type: "timestamptz" },
      {
        expr: `coalesce(x.${r("createdAt")}, '-infinity'::timestamptz)`,
        dir: "desc",
        type: "timestamptz",
      },
      { expr: `x.${r("id")}`, dir: "asc", type: "uuid" },
    ],
    rowJson: `jsonb_build_object('id', x.${r("id")}, 'meterId', x.${r("meter")}, 'value', x.${r("value")}::text, 'readAt', x.${r("readAt")}, 'readBy', x.${r("readBy")}, 'replaced', x.${r("replaced")}, 'reason', x.${r("reason")}, 'correctsId', x.${r("corrects")}, 'voidedAt', x.${r("voidedAt")}, 'voidedBy', x.${r("voidedBy")})`,
    invalid: q.invalid,
  } as const;

  const assets = q.follows ? ctx.of("assets") : undefined;

  const correctAsset =
    assets === undefined
      ? ""
      : `
  if v_old.${r("assetReading")} is not null then
    if correct_meter_reading.value is null then
      delete from ${assets.table("meterReadings")} s where s.${assets.col("meterReadings", "id")} = v_old.${r("assetReading")};
    else
      update ${assets.table("meterReadings")} s set
        ${assets.col("meterReadings", "value")} = correct_meter_reading.value,
        ${assets.col("meterReadings", "reason")} = trim(correct_meter_reading.reason)
      where s.${assets.col("meterReadings", "id")} = v_old.${r("assetReading")};
    end if;
  end if;`;

  const replaceAsset =
    assets === undefined
      ? ""
      : `
  if v_row.${m("assetUnit")} is not null then
    if replace_maintenance_meter.final_value is not null then
      ${writeAssetReading(ctx, q, { id: "v_final", value: "replace_maintenance_meter.final_value", readAt: "v_at - interval '1 microsecond'", reason: "null" })}
    end if;
    ${writeAssetReading(ctx, q, { id: "v_start", value: "v_value", readAt: "v_at", reason: "trim(replace_maintenance_meter.reason)" })}
  end if;`;

  const linked = (id: string): string =>
    assets === undefined
      ? "null"
      : `case when v_row.${m("assetUnit")} is not null then ${id} end`;

  return `
-- Corrects a reading, or takes it back when value is null. The old row stays
-- in the history, voided, and the meter and its plans count from what is left.
-- Needs maintenance.manage, or maintenance.record for a reading the caller
-- recorded.
create or replace function ${fn("correct_meter_reading")}(reading_id uuid, value numeric, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
  v_old ${readings};
  v_meter uuid;
begin
  select x.${r("meter")} into v_meter from ${readings} x where x.${r("id")} = correct_meter_reading.reading_id;
  -- The meter locks first, as record_meter_reading does.
  select * into v_row from ${meters} x where x.${m("id")} = v_meter for update;
  if v_row.${m("id")} is null or not ${q.allowed(`v_row.${m("tenant")}`, q.read)} then
    ${readingMissing}
  end if;
  select * into v_old from ${readings} x where x.${r("id")} = correct_meter_reading.reading_id for update;
  if v_old.${r("id")} is null then
    ${readingMissing}
  end if;
  if not ${q.allowed(`v_row.${m("tenant")}`, q.manage)}
      and not (v_old.${r("readBy")} is not null and v_old.${r("readBy")} = auth.uid() and ${q.allowed(`v_row.${m("tenant")}`, q.record)}) then
    ${q.forbidden("not allowed to correct this meter reading")}
  end if;
  ${reasonCheck("correct_meter_reading")}
  if v_old.${r("voidedAt")} is not null then
    ${conflict("MAINTENANCE_METER_READING_VOIDED", "the reading is already corrected")}
  end if;
  if correct_meter_reading.value < 0 then
    ${q.invalid("a reading is a number of 0 or more")}
  end if;
  update ${readings} x set ${r("voidedAt")} = now(), ${r("voidedBy")} = auth.uid(), ${r("reason")} = trim(correct_meter_reading.reason), ${r("assetReading")} = null
  where x.${r("id")} = v_old.${r("id")};
  if correct_meter_reading.value is not null then
    if not v_old.${r("replaced")} then
      perform ${fn("check_meter_reading")}(v_row.${m("id")}, correct_meter_reading.value, v_old.${r("readAt")}, coalesce(v_old.${r("createdAt")}, '-infinity'::timestamptz));
    end if;
    insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")}, ${r("replaced")}, ${r("reason")}, ${r("assetReading")}, ${r("corrects")}, ${r("createdAt")})
    values (v_old.${r("tenant")}, v_old.${r("meter")}, correct_meter_reading.value, v_old.${r("readAt")}, auth.uid(), v_old.${r("replaced")},
      case when v_old.${r("replaced")} then v_old.${r("reason")} end, v_old.${r("assetReading")}, v_old.${r("id")}, v_old.${r("createdAt")});
  end if;${correctAsset}
  perform ${fn("refresh_maintenance_meter")}(v_row.${m("id")});
  select * into v_row from ${meters} x where x.${m("id")} = v_row.${m("id")};
  ${ctx.record({
    type: "maintenance_meter_reading.corrected",
    payload: `jsonb_build_object('organizationId', v_row.${m("tenant")}, 'meterId', v_row.${m("id")}, 'readingId', v_old.${r("id")}, 'value', correct_meter_reading.value::text, 'reason', trim(correct_meter_reading.reason))`,
    subject: `'maintenance-meters/' || v_row.${m("id")}::text`,
    tenant: `v_row.${m("tenant")}`,
    audit: audit("meter reading corrected"),
  })}
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("correct_meter_reading")}(uuid, numeric, text)`)}

-- Starts a new or reset meter at start_value. final_value is what the old one
-- showed last, when that is higher than its latest reading. The total goes on,
-- so plans stay where they were. Needs maintenance.manage.
create or replace function ${fn("replace_maintenance_meter")}(meter_id uuid, reason text, start_value numeric default 0, final_value numeric default null, replaced_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
  v_at timestamptz := coalesce(replace_maintenance_meter.replaced_at, now());
  v_value numeric := coalesce(replace_maintenance_meter.start_value, 0);
  v_final uuid := gen_random_uuid();
  v_start uuid := gen_random_uuid();
begin
  select * into v_row from ${meters} x where x.${m("id")} = replace_maintenance_meter.meter_id for update;
  if not found or not ${q.allowed(`v_row.${m("tenant")}`, q.read)} then
    ${q.meterMissing}
  end if;
  if not ${q.allowed(`v_row.${m("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to replace meters")}
  end if;
  ${reasonCheck("replace_maintenance_meter")}
  if v_value < 0 or replace_maintenance_meter.final_value < v_row.${m("reading")} then
    ${q.invalid("the start value is 0 or more and the final value is not below the latest reading")}
  end if;
  if v_at < v_row.${m("readAt")} then
    ${q.invalid("a meter is replaced after its latest reading")}
  end if;
  -- Leaves room for the final reading between the latest one and the new meter.
  v_at := greatest(v_at, v_row.${m("readAt")} + interval '2 microseconds');
  if replace_maintenance_meter.final_value is not null then
    insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")}, ${r("assetReading")})
    values (v_row.${m("tenant")}, v_row.${m("id")}, replace_maintenance_meter.final_value, v_at - interval '1 microsecond', auth.uid(), ${linked("v_final")});
  end if;
  insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")}, ${r("replaced")}, ${r("reason")}, ${r("assetReading")})
  values (v_row.${m("tenant")}, v_row.${m("id")}, v_value, v_at, auth.uid(), true, trim(replace_maintenance_meter.reason), ${linked("v_start")});${replaceAsset}
  perform ${fn("refresh_maintenance_meter")}(v_row.${m("id")});
  select * into v_row from ${meters} x where x.${m("id")} = v_row.${m("id")};
  ${ctx.record({
    type: "maintenance_meter.replaced",
    payload: `jsonb_build_object('organizationId', v_row.${m("tenant")}, 'meterId', v_row.${m("id")}, 'value', v_value::text, 'readAt', v_at, 'reason', trim(replace_maintenance_meter.reason))`,
    subject: `'maintenance-meters/' || v_row.${m("id")}::text`,
    tenant: `v_row.${m("tenant")}`,
    audit: audit("meter replaced"),
  })}
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("replace_maintenance_meter")}(uuid, text, numeric, numeric, timestamptz)`)}

-- The readings of a meter, newest first. filters is { voided: true to include
-- the corrected ones, limit, after, paged }. Needs maintenance.read.
create or replace function ${fn("list_meter_readings")}(meter_id uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_meter_readings.filters, '{}'::jsonb);
  ${listDeclare(list)}
begin
  if not exists (
    select 1 from ${meters} x where x.${m("id")} = list_meter_readings.meter_id and ${q.allowed(`x.${m("tenant")}`, q.read)}
  ) then
    ${q.meterMissing}
  end if;
  ${listBody(list)}
end;
$$;
${userGrant(`${fn("list_meter_readings")}(uuid, jsonb)`)}
${q.follows ? followFunction(ctx, q) : ""}`;
}

function followFunction(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, meters } = q;

  return `
-- Makes a meter follow its asset's own readings in asset_unit, or stop when it
-- is null. It takes over the readings the asset already has. Needs
-- maintenance.manage.
create or replace function ${fn("follow_asset_readings")}(meter_id uuid, asset_unit text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
begin
  select * into v_row from ${meters} x where x.${m("id")} = follow_asset_readings.meter_id for update;
  if not found or not ${q.allowed(`v_row.${m("tenant")}`, q.read)} then
    ${q.meterMissing}
  end if;
  if not ${q.allowed(`v_row.${m("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  if follow_asset_readings.asset_unit is not null and (
    v_row.${m("asset")} is null or follow_asset_readings.asset_unit !~ '^[a-z][a-z0-9_]{0,40}$'
    or not ${assetExists(ctx, `v_row.${m("asset")}`, `v_row.${m("tenant")}`)}
  ) then
    ${q.invalid("asset_unit needs an asset of this organization and a unit in lower case")}
  end if;
  perform ${fn("set_meter_asset_unit")}(v_row.${m("id")}, follow_asset_readings.asset_unit);
  select * into v_row from ${meters} x where x.${m("id")} = v_row.${m("id")};
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("follow_asset_readings")}(uuid, text)`)}
`;
}
