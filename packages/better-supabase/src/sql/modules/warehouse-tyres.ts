import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecord, loadRecordUnguarded } from "../record-guard.ts";
import { fail, lockTable, userGrant } from "../shared.ts";
import { warehouseSql } from "./warehouse-sql.ts";
import { TYRE_MINIMUM_TREAD_MM, TYRE_SEASONS } from "./warehouse-values.ts";

const SEASONS = TYRE_SEASONS.map((season) => `'${season}'`).join(", ");

/**
 * The tyre hotel: the tyre sets of a vehicle with their season, tread depth,
 * storage label and the date they are due to be swapped.
 */
export function warehouseTyres(ctx: BlockSqlContext): string {
  const q = warehouseSql(ctx);
  const { fn } = q;
  const idType = ctx.idType;
  const sets = ctx.table("tyreSets");
  const t = (column: string): string => ctx.col("tyreSets", column);

  const index = (suffix: string): string =>
    sqlIdent(`bsb_${ctx.tableName("tyreSets").name}_${suffix}`);

  const missing = fail(
    "WAREHOUSE_TYRE_SET_NOT_FOUND",
    "no such tyre set",
    "P0002",
  );

  const row = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${t("id")}, 'organizationId', ${alias}.${t("tenant")}, 'assetId', ${alias}.${t("asset")},
    'label', ${alias}.${t("label")}, 'season', ${alias}.${t("season")}, 'brand', ${alias}.${t("brand")}, 'size', ${alias}.${t("size")},
    'treadDepthMm', (${alias}.${t("treadDepth")} / 10.0)::numeric(3, 1)::text, 'measuredOn', ${alias}.${t("measuredOn")},
    'belowMinimum', coalesce(${alias}.${t("treadDepth")} < ${Math.round(TYRE_MINIMUM_TREAD_MM * 10)}, false),
    'stored', ${alias}.${t("stored")}, 'storageLabel', ${alias}.${t("storageLabel")}, 'storedOn', ${alias}.${t("storedOn")},
    'swapDueOn', ${alias}.${t("swapDueOn")}, 'swapDue', coalesce(${alias}.${t("swapDueOn")} <= current_date, false),
    'note', ${alias}.${t("note")}, 'createdAt', ${alias}.${t("createdAt")}, 'updatedAt', ${alias}.${t("updatedAt")})`;

  return `
-- A set of tyres of one vehicle, kept at the vehicle or in the tyre hotel.
-- The asset is the vehicle, an assets record. A stored set has a storage
-- label, such as a rack and a shelf, and swap_due_on is when it is due to go
-- back on the vehicle or into storage.
create table if not exists ${sets} (
  ${t("id")} uuid primary key default gen_random_uuid(),
  ${t("tenant")} ${idType} not null,
  ${t("asset")} uuid not null,
  ${t("label")} text not null check (char_length(${t("label")}) between 1 and 200),
  ${t("season")} text not null check (${t("season")} in (${SEASONS})),
  ${t("brand")} text check (${t("brand")} is null or char_length(${t("brand")}) between 1 and 100),
  ${t("size")} text check (${t("size")} is null or char_length(${t("size")}) between 1 and 40),
  -- The lowest tread depth measured over the set, in tenths of a millimetre.
  ${t("treadDepth")} integer check (${t("treadDepth")} is null or (${t("treadDepth")} >= 0 and ${t("treadDepth")} <= 200)),
  ${t("measuredOn")} date,
  ${t("stored")} boolean not null default false,
  ${t("storageLabel")} text check (${t("storageLabel")} is null or char_length(${t("storageLabel")}) between 1 and 100),
  ${t("storedOn")} date,
  ${t("swapDueOn")} date,
  ${t("note")} text check (${t("note")} is null or char_length(${t("note")}) between 1 and 1000),
  ${t("createdBy")} uuid,
  ${t("createdAt")} timestamptz not null default now(),
  ${t("updatedAt")} timestamptz not null default now(),
  check (not ${t("stored")} or ${t("storageLabel")} is not null),
  unique (${t("tenant")}, ${t("asset")}, ${t("label")})
);
create index if not exists ${index("swap_idx")} on ${sets} (${t("tenant")}, ${t("swapDueOn")}) where ${t("swapDueOn")} is not null;
create index if not exists ${index("storage_idx")} on ${sets} (${t("tenant")}, ${t("storageLabel")}) where ${t("stored")};
${lockTable(sets, { read: true })}
${renderPolicy(
  makePolicy({
    table: sets,
    name: index("read"),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(t("tenant"), q.read),
  }),
  { target: sets },
)}

-- Creates a tyre set, or changes the one named by input.id. input is { id,
-- assetId, label, season, brand, size, treadDepthMm, measuredOn, stored,
-- storageLabel, storedOn, swapDueOn, note }. A stored set needs a
-- storageLabel; taking it out of storage (stored false) clears the label.
-- Needs warehouse.manage.
create or replace function ${fn("save_tyre_set")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${sets};
  v_id uuid;
  v_asset uuid;
  v_label text;
  v_season text;
  v_stored boolean;
  v_storage text;
  v_in jsonb := save_tyre_set.input;
begin
  if not ${q.allowed("save_tyre_set.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage tyre sets")}
  end if;
  if jsonb_typeof(v_in) is distinct from 'object' then
    ${q.invalid("input must be an object")}
  end if;
  begin
    v_id := nullif(v_in ->> 'id', '')::uuid;
    v_asset := nullif(v_in ->> 'assetId', '')::uuid;
    v_label := nullif(btrim(v_in ->> 'label'), '');
    v_season := v_in ->> 'season';
    v_stored := (v_in ->> 'stored')::boolean;
    v_storage := nullif(btrim(v_in ->> 'storageLabel'), '');
    perform (v_in ->> 'treadDepthMm')::numeric, (v_in ->> 'measuredOn')::date, (v_in ->> 'storedOn')::date, (v_in ->> 'swapDueOn')::date;
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    ${q.invalid("assetId is a uuid, treadDepthMm a number, the dates are YYYY-MM-DD and stored a boolean")}
  end;
  if v_id is not null then
    ${loadRecordUnguarded(
      `select * into v_row from ${sets} x
    where x.${t("id")} = v_id and x.${t("tenant")} = save_tyre_set.tenant for update;`,
      missing,
      "organization argument",
      4,
    )}
    v_asset := coalesce(v_asset, v_row.${t("asset")});
    v_label := coalesce(v_label, v_row.${t("label")});
    v_season := coalesce(v_season, v_row.${t("season")});
    v_stored := coalesce(v_stored, v_row.${t("stored")});
    v_storage := case when v_in ? 'storageLabel' then v_storage else v_row.${t("storageLabel")} end;
  end if;
  v_stored := coalesce(v_stored, false);
  if v_stored is not true then
    v_storage := null;
  end if;
  if v_asset is null or v_label is null or v_season is null then
    ${q.invalid("a tyre set needs an assetId, a label and a season")}
  end if;
  if v_stored and v_storage is null then
    ${q.invalid("a stored tyre set needs a storageLabel")}
  end if;
  begin
    if v_id is null then
      insert into ${sets} (${t("tenant")}, ${t("asset")}, ${t("label")}, ${t("season")}, ${t("brand")}, ${t("size")}, ${t("treadDepth")}, ${t("measuredOn")}, ${t("stored")}, ${t("storageLabel")}, ${t("storedOn")}, ${t("swapDueOn")}, ${t("note")}, ${t("createdBy")})
      values (save_tyre_set.tenant, v_asset, v_label, v_season, nullif(btrim(v_in ->> 'brand'), ''), nullif(btrim(v_in ->> 'size'), ''),
        round((v_in ->> 'treadDepthMm')::numeric * 10)::integer, (v_in ->> 'measuredOn')::date, v_stored, v_storage,
        case when v_stored then coalesce((v_in ->> 'storedOn')::date, current_date) end,
        (v_in ->> 'swapDueOn')::date, nullif(btrim(v_in ->> 'note'), ''), auth.uid())
      returning * into v_row;
    else
      update ${sets} x set
        ${t("asset")} = v_asset, ${t("label")} = v_label, ${t("season")} = v_season,
        ${t("brand")} = case when v_in ? 'brand' then nullif(btrim(v_in ->> 'brand'), '') else x.${t("brand")} end,
        ${t("size")} = case when v_in ? 'size' then nullif(btrim(v_in ->> 'size'), '') else x.${t("size")} end,
        ${t("treadDepth")} = case when v_in ? 'treadDepthMm' then round((v_in ->> 'treadDepthMm')::numeric * 10)::integer else x.${t("treadDepth")} end,
        ${t("measuredOn")} = case when v_in ? 'measuredOn' then (v_in ->> 'measuredOn')::date else x.${t("measuredOn")} end,
        ${t("stored")} = v_stored, ${t("storageLabel")} = v_storage,
        ${t("storedOn")} = case when not v_stored then null when v_in ? 'storedOn' then (v_in ->> 'storedOn')::date else coalesce(x.${t("storedOn")}, current_date) end,
        ${t("swapDueOn")} = case when v_in ? 'swapDueOn' then (v_in ->> 'swapDueOn')::date else x.${t("swapDueOn")} end,
        ${t("note")} = case when v_in ? 'note' then nullif(btrim(v_in ->> 'note'), '') else x.${t("note")} end,
        ${t("updatedAt")} = now()
      where x.${t("id")} = v_row.${t("id")}
      returning * into v_row;
    end if;
  exception when unique_violation then
    ${q.invalid("the vehicle already has a tyre set with this label")}
  when check_violation then
    ${q.invalid("the season is summer, winter or all_season, the tread depth 0 to 20 mm and the texts within their limits")}
  end;
  return ${row("v_row")};
end;
$$;
${userGrant(`${fn("save_tyre_set")}(${idType}, jsonb)`)}

-- Deletes a tyre set. Returns false when it was already gone. Needs
-- warehouse.manage.
create or replace function ${fn("delete_tyre_set")}(set_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${sets};
begin
  ${loadRecord(`select * into v_row from ${sets} x where x.${t("id")} = delete_tyre_set.set_id for update;`, "return false;", q.hide(`v_row.${t("tenant")}`, "return false;"))}
  if not ${q.allowed(`v_row.${t("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to manage tyre sets")}
  end if;
  delete from ${sets} x where x.${t("id")} = v_row.${t("id")};
  return true;
end;
$$;
${userGrant(`${fn("delete_tyre_set")}(uuid)`)}

-- The tyre sets of an organization, by vehicle and season. filters may hold
-- assetId, season and stored. Needs warehouse.read.
create or replace function ${fn("list_tyre_sets")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_tyre_sets.filters, '{}'::jsonb);
begin
  if not ${q.allowed("list_tyre_sets.tenant", q.read)} then
    ${q.forbidden("not allowed to read tyre sets")}
  end if;
  begin
    return coalesce((
      select jsonb_agg(${row("x")} order by x.${t("asset")}, x.${t("season")}, x.${t("label")}, x.${t("id")})
      from ${sets} x
      where x.${t("tenant")} = list_tyre_sets.tenant
        and (v_filters ->> 'assetId' is null or x.${t("asset")} = (v_filters ->> 'assetId')::uuid)
        and (v_filters ->> 'season' is null or x.${t("season")} = v_filters ->> 'season')
        and (v_filters ->> 'stored' is null or x.${t("stored")} = (v_filters ->> 'stored')::boolean)
    ), '[]'::jsonb);
  exception when invalid_text_representation then
    ${q.invalid("assetId is a uuid and stored a boolean")}
  end;
end;
$$;
${userGrant(`${fn("list_tyre_sets")}(${idType}, jsonb)`)}

-- The sets due to be swapped within days_ahead days (14 by default), the
-- overdue ones included, the earliest first: the swap reminder list. Needs
-- warehouse.read.
create or replace function ${fn("list_tyre_swaps_due")}(tenant ${idType}, days_ahead integer default 14)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${q.allowed("list_tyre_swaps_due.tenant", q.read)} then
    ${q.forbidden("not allowed to read tyre sets")}
  end if;
  if list_tyre_swaps_due.days_ahead is null or list_tyre_swaps_due.days_ahead not between 0 and 365 then
    ${q.invalid("daysAhead is 0 to 365")}
  end if;
  return coalesce((
    select jsonb_agg(${row("x")} order by x.${t("swapDueOn")}, x.${t("asset")}, x.${t("id")})
    from ${sets} x
    where x.${t("tenant")} = list_tyre_swaps_due.tenant and x.${t("swapDueOn")} is not null
      and x.${t("swapDueOn")} <= current_date + list_tyre_swaps_due.days_ahead
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_tyre_swaps_due")}(${idType}, integer)`)}
`;
}
