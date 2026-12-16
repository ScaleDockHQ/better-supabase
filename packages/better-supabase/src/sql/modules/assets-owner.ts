import type { BlockSqlContext } from "../context.ts";
import type { AssetOwner } from "./assets-owner-option.ts";
import type { AssetSqlHelpers } from "./assets-transfer.ts";

import { sqlIdent } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, pageSize, triggerGrant, userGrant } from "../shared.ts";
import { ASSET_OWNERSHIPS, ownershipCheck } from "./assets-links.ts";
import {
  assetOwner,
  ownerNameOf,
  ownerReadsOwnPeriods,
  ownsPeriod,
} from "./assets-owner-option.ts";
import {
  assetColumn,
  assetStatus,
  holder,
  holdsPair,
  isRetired,
  readsAsset,
  readsAssetAsMember,
} from "./assets-shape.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const OWNER_AT = "bsb_assets.owner_at";
const OWNER_NOTE = "bsb_assets.owner_note";

/**
 * The ownership history table and the trigger that keeps it in step with the
 * assets table: every change of the owner or the ownership, by `transfer` or by
 * the app's own writes, ends the open period and opens the next one.
 */
export function ownershipTablesSql(ctx: BlockSqlContext): string {
  const owner = assetOwner(ctx);

  if (owner === undefined) {
    return "";
  }

  const assets = ctx.table("assets");
  const ownerships = ctx.table("ownerships");
  const s = (column: string): string => ctx.col("assets", column);
  const o = (column: string): string => ctx.col("ownerships", column);
  const fn = ctx.fn("asset_record_owner");
  const kind = ctx.has("assets", "ownership");

  const column = (logical: string, definition: (name: string) => string) =>
    ctx.has("ownerships", logical)
      ? `\n  ${definition(ctx.col("ownerships", logical))},`
      : "";

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("ownerships").name}_${suffix}`);

  const named = ctx.has("ownerships", "ownerName");
  const read = ctx.permission("read", moduleOperations("assets").read);

  // The asset rows y the caller reads other than as its owner, as the assets
  // table's own policy states them.
  const memberReads = holdsPair(ctx)
    ? `(${ctx.scope.check(`y.${s("tenant")}`, read)} or (y.${s("assigneeType")} = 'member' and y.${s("assigneeId")} = (select auth.uid())::text))`
    : ctx.scope.check(`y.${s("tenant")}`, read);

  const nameColumn = (name: string): string =>
    `${name} text check (${name} is null or length(${name}) <= 400)`;

  const ownerName = (id: string): string => ownerNameOf(owner, id);
  const overlap = ctx.fn("asset_ownership_check_overlap");

  const values = [
    [o("tenant"), `new.${s("tenant")}`],
    [o("asset"), `new.${s("id")}`],
    [o("owner"), `new.${s("owner")}`],
    ...(named ? [[o("ownerName"), ownerName(`new.${s("owner")}`)]] : []),
    [o("ownership"), kind ? `new.${s("ownership")}::text` : "null"],
    ...(ctx.has("ownerships", "note") ? [[o("note"), "v_note"]] : []),
    ...(ctx.has("ownerships", "changedBy")
      ? [[o("changedBy"), "auth.uid()"]]
      : []),
    [o("startedAt"), "v_at"],
  ] as const;

  return `
create table if not exists ${ownerships} (
  ${o("id")} uuid primary key default gen_random_uuid(),
  ${o("tenant")} ${ctx.idType} not null,
  ${o("asset")} uuid not null references ${assets} (${s("id")}) on delete cascade,
  ${o("owner")} ${owner.idType}${owner.references === undefined ? "" : ` references ${owner.references} (id) on delete ${owner.name === undefined ? "cascade" : "set null"}`},
  -- ${ASSET_OWNERSHIPS.join(", ")}.
  ${o("ownership")} text ${ownershipCheck(o("ownership"))},${column("ownerName", nameColumn)}${column("note", (note) => `${note} text check (${note} is null or length(${note}) <= 2000)`)}${column("changedBy", (by) => `${by} uuid`)}
  ${o("startedAt")} timestamptz not null default now(),
  ${o("endedAt")} timestamptz,
  check (${o("endedAt")} is null or ${o("endedAt")} >= ${o("startedAt")})
);${
    named && ctx.owns("ownerships")
      ? `
alter table ${ownerships} add column if not exists ${nameColumn(o("ownerName"))};`
      : ""
  }${
    owner.name !== undefined &&
    owner.references !== undefined &&
    ctx.owns("ownerships")
      ? `
-- Deleting an owner keeps its periods, with the stored name, from now on.
do $$
declare
  v_name text;
begin
  for v_name in
    select c.conname from pg_constraint c
    where c.conrelid = '${ownerships}'::regclass and c.contype = 'f' and c.confdeltype = 'c'
      and c.confrelid = '${owner.references}'::regclass
  loop
    execute format('alter table ${ownerships} drop constraint %I', v_name);
    alter table ${ownerships} add foreign key (${o("owner")}) references ${owner.references} (id) on delete set null;
  end loop;
end;
$$;`
      : ""
  }
create unique index if not exists ${index("open_idx")} on ${ownerships} (${o("asset")}) where ${o("endedAt")} is null;
create index if not exists ${index("history_idx")} on ${ownerships} (${o("asset")}, ${o("startedAt")} desc);
create index if not exists ${index("owner_idx")} on ${ownerships} (${o("owner")}, ${o("startedAt")} desc) where ${o("owner")} is not null;

-- Keeps an asset's ownership periods from overlapping, so a backdated period
-- fits between the others. It locks the asset, which serializes its writers.
create or replace function ${overlap}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform 1 from ${assets} x where x.${s("id")} = new.${o("asset")} for update;
  if exists (
    select 1 from ${ownerships} y
    where y.${o("asset")} = new.${o("asset")} and y.${o("id")} <> new.${o("id")}
      and tstzrange(y.${o("startedAt")}, y.${o("endedAt")}, '[)') && tstzrange(new.${o("startedAt")}, new.${o("endedAt")}, '[)')
  ) then
    ${fail("ASSETS_OWNERSHIP_OVERLAP", "an ownership period can't overlap another period of the same asset", "23P01")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${overlap}()`)}
drop trigger if exists ${ctx.trigger("asset_ownerships_no_overlap")} on ${ownerships};
create trigger ${ctx.trigger("asset_ownerships_no_overlap")} before insert or update of ${o("asset")}, ${o("startedAt")}, ${o("endedAt")} on ${ownerships}
  for each row execute function ${overlap}();
${lockModuleTable(ctx, "ownerships", { read: true })}
${renderPolicy(
  makePolicy({
    table: ownerships,
    name: sqlIdent(`${ctx.tableName("ownerships").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ownerReadsOwnPeriods(ctx)
      ? `${o("asset")} in (select y.${s("id")} from ${assets} y where ${memberReads})
    or (${ownsPeriod(ctx, o("owner"))} and ${o("asset")} in (select y.${s("id")} from ${assets} y))`
      : `${o("asset")} in (select y.${s("id")} from ${assets} y)`,
  }),
  { target: ownerships },
)}

-- Ends the open ownership period and opens the next one whenever an asset's
-- owner${kind ? " or ownership" : ""} changes, so the history follows every write. transfer_asset
-- passes its effective date and note through ${OWNER_AT} and
-- ${OWNER_NOTE}; other writes date the change now.
create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_at timestamptz := coalesce(nullif(current_setting('${OWNER_AT}', true), '')::timestamptz, now());
  v_note text := nullif(current_setting('${OWNER_NOTE}', true), '');
  v_open timestamptz;
begin
  if tg_op = 'UPDATE' and new.${s("owner")} is not distinct from old.${s("owner")}${kind ? ` and new.${s("ownership")}::text is not distinct from old.${s("ownership")}::text` : ""} then
    return null;
  end if;
  select y.${o("startedAt")} into v_open from ${ownerships} y where y.${o("asset")} = new.${s("id")} and y.${o("endedAt")} is null for update;
  if v_open > v_at then
    ${fail("ASSETS_TRANSFER_DATE_INVALID", "an ownership change can't be dated before the current owner's start", "22023")}
  end if;
  update ${ownerships} y set ${o("endedAt")} = v_at
    where y.${o("asset")} = new.${s("id")} and y.${o("endedAt")} is null;
  if new.${s("owner")} is not null${kind ? ` or new.${s("ownership")} is not null` : ""} then
    insert into ${ownerships} (${values.map(([name]) => name).join(", ")})
    values (${values.map(([, value]) => value).join(", ")});
  end if;
  return null;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${ctx.trigger("assets_owner_history")} on ${assets};
create trigger ${ctx.trigger("assets_owner_history")} after insert or update of ${kind ? `${s("owner")}, ${s("ownership")}` : s("owner")} on ${assets}
  for each row execute function ${fn}();
`;
}

/**
 * The open ownership period of every asset that has an owner or an ownership
 * and no period yet, from its creation, for an app that turns `owner` on over
 * assets it already has. A second run adds nothing.
 */
export function ownershipData(ctx: BlockSqlContext): string {
  if (!ctx.manages || assetOwner(ctx) === undefined) {
    return "";
  }

  const s = (column: string): string => ctx.col("assets", column);
  const o = (column: string): string => ctx.col("ownerships", column);
  const kind = ctx.has("assets", "ownership");

  const owner = assetOwner(ctx)!;
  const named = ctx.has("ownerships", "ownerName");

  return `insert into ${ctx.table("ownerships")} (${o("tenant")}, ${o("asset")}, ${o("owner")}${named ? `, ${o("ownerName")}` : ""}, ${o("ownership")}, ${o("startedAt")})
select x.${s("tenant")}, x.${s("id")}, x.${s("owner")}${named ? `, ${ownerNameOf(owner, `x.${s("owner")}`)}` : ""}, ${kind ? `x.${s("ownership")}::text` : "null"}, x.${s("createdAt")}
from ${ctx.table("assets")} x
where (x.${s("owner")} is not null${kind ? ` or x.${s("ownership")} is not null` : ""})
  and not exists (select 1 from ${ctx.table("ownerships")} y where y.${o("asset")} = x.${s("id")});
`;
}

/**
 * `transfer_asset` over the typed owner: it checks the owner and writes the
 * owner and ownership columns; the trigger records the period.
 */
export function ownerTransferSql(
  ctx: BlockSqlContext,
  owner: AssetOwner,
  h: AssetSqlHelpers,
): string {
  const assets = ctx.table("assets");
  const ownerships = ctx.table("ownerships");
  const s = (column: string): string => ctx.col("assets", column);
  const o = (column: string): string => ctx.col("ownerships", column);
  const fn = ctx.fn("transfer_asset");
  const record = ctx.fn("record_asset_ownership_period");
  const assign = ctx.permission("assign", moduleOperations("assets").assign);

  const ownerId = tryColumnType(
    assets,
    ctx.colName("assets", "owner"),
    "transfer_asset.owner_id",
  );

  return `
-- Moves an asset to a new owner: sets ownership (${ASSET_OWNERSHIPS.join(", ")})
-- and the ${owner.type} that owns it, which ${ASSET_OWNERSHIPS[0]} needs and
-- stock refuses. The ownership history gets a period from effective_at (default
-- now); the asset's assignment to a member stays.
create or replace function ${fn}(asset_id uuid, ownership text, owner_type text default null, owner_id text default null, note text default null, effective_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_previous text;
  v_owner ${owner.idType};
  v_open timestamptz;
  v_at timestamptz := coalesce(transfer_asset.effective_at, now());
begin
  select * into v_row from ${assets} x where x.${s("id")} = transfer_asset.asset_id for update;
  if not found or not ${readsAsset(ctx, "v_row")} then
    ${h.assetMissing}
  end if;
  if not ${h.allowed(`v_row.${s("tenant")}`, assign)} then
    ${h.forbidden("not allowed to assign assets")}
  end if;
  if ${isRetired(ctx, "v_row")} then
    ${fail("ASSETS_RETIRED", "a retired asset can't change owner", "55000")}
  end if;
  if transfer_asset.ownership is null or transfer_asset.ownership not in (${ASSET_OWNERSHIPS.map((value) => `'${value}'`).join(", ")}) then
    ${h.invalid("ASSETS_OWNERSHIP_INVALID", `ownership must be one of ${ASSET_OWNERSHIPS.join(", ")}`)}
  end if;
  if transfer_asset.owner_type is distinct from '${owner.type}' and transfer_asset.owner_type is not null then
    ${h.invalid("ASSETS_OWNER_INVALID", `the owner must be a ${owner.type}`)}
  end if;
  if transfer_asset.owner_id is not null then
    v_owner := ${ownerId};
    if v_owner is null then
      ${h.invalid("ASSETS_OWNER_INVALID", `owner_id is not a ${owner.type} id`)}
    end if;${
      owner.references === undefined || owner.tenant === undefined
        ? ""
        : `
    if not exists (
      select 1 from ${owner.references} r where r.id = v_owner and r.${owner.tenant} = v_row.${s("tenant")}
    ) then
      ${fail("ASSETS_OWNER_NOT_FOUND", `the ${owner.type} doesn't exist in this organization`, "P0002")}
    end if;`
    }
  end if;
  if transfer_asset.ownership = 'stock' and v_owner is not null then
    ${h.invalid("ASSETS_OWNERSHIP_INVALID", "an asset in stock has no owner")}
  end if;
  if transfer_asset.ownership = 'customer' and v_owner is null then
    ${h.invalid("ASSETS_OWNER_INVALID", `a customer-owned asset needs a ${owner.type}`)}
  end if;
  select y.${o("startedAt")} into v_open from ${ownerships} y where y.${o("asset")} = v_row.${s("id")} and y.${o("endedAt")} is null;
  if v_at > now() or v_open > v_at then
    ${h.invalid("ASSETS_TRANSFER_DATE_INVALID", "effective_at can't be in the future or before the current owner's start")}
  end if;${h.refuse("ownerships", "note", "nullif(trim(transfer_asset.note), '')", "note")}
  v_previous := v_row.${s("ownership")}::text;
  if v_owner is not null then
    ${ctx.hook("before_asset_assign", [
      ["uuid", `v_row.${s("id")}`],
      ["text", `'${owner.type}'`],
      ["text", "v_owner::text"],
    ])}
  end if;
  perform set_config('${OWNER_AT}', v_at::text, true);
  perform set_config('${OWNER_NOTE}', coalesce(nullif(trim(transfer_asset.note), ''), ''), true);
  update ${assets} x set ${s("ownership")} = ${ctx.cast("assets", "ownership", "transfer_asset.ownership")}, ${s("owner")} = v_owner, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  perform set_config('${OWNER_AT}', '', true);
  perform set_config('${OWNER_NOTE}', '', true);
  ${ctx.record({
    type: "asset.transferred",
    payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'kind', ${assetColumn(ctx, "v_row", "kind")}, 'name', v_row.${s("name")}, 'status', ${assetStatus(ctx, "v_row")}, 'locationId', ${assetColumn(ctx, "v_row", "location")}, 'assigneeType', ${holder(ctx, "v_row", "assigneeType")}, 'assigneeId', ${holder(ctx, "v_row", "assigneeId")}, 'ownership', v_row.${s("ownership")}::text, 'previousOwnership', v_previous, 'effectiveAt', v_at)`,
    subject: `'assets/' || v_row.${s("id")}::text`,
    tenant: `v_row.${s("tenant")}`,
    audit: {
      category: "data",
      targetType: "asset",
      recordId: `v_row.${s("id")}::text`,
      targetLabel: `v_row.${s("name")}`,
      summary: "'transferred asset'",
    },
  })}
  if v_owner is not null then
    ${ctx.hook("after_asset_assign", [["uuid", `v_row.${s("id")}`]])}
  end if;
  return ${h.assetJson("v_row")};
end;
$$;
${userGrant(`${fn}(uuid, text, text, text, text, timestamptz)`)}

-- Records a past ownership period, such as a former owner from before the
-- asset was in the app: started_at and ended_at set by the caller, ended
-- before now, and never overlapping the asset's other periods. The asset's
-- current owner doesn't change.${
    ctx.has("ownerships", "ownerName")
      ? " owner_name is stored as given, or read from the owner when left out."
      : ""
  }
create or replace function ${record}(asset_id uuid, ownership text, started_at timestamptz, ended_at timestamptz, owner_id text default null, owner_name text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_owner ${owner.idType};
  v_id uuid;
begin
  select * into v_row from ${assets} x where x.${s("id")} = record_asset_ownership_period.asset_id for update;
  if not found or not ${readsAsset(ctx, "v_row")} then
    ${h.assetMissing}
  end if;
  if not ${h.allowed(`v_row.${s("tenant")}`, assign)} then
    ${h.forbidden("not allowed to assign assets")}
  end if;
  if record_asset_ownership_period.ownership is null or record_asset_ownership_period.ownership not in (${ASSET_OWNERSHIPS.map((value) => `'${value}'`).join(", ")}) then
    ${h.invalid("ASSETS_OWNERSHIP_INVALID", `ownership must be one of ${ASSET_OWNERSHIPS.join(", ")}`)}
  end if;
  if record_asset_ownership_period.started_at is null or record_asset_ownership_period.ended_at is null
    or record_asset_ownership_period.ended_at < record_asset_ownership_period.started_at
    or record_asset_ownership_period.ended_at > now() then
    ${h.invalid("ASSETS_TRANSFER_DATE_INVALID", "a past period needs started_at and ended_at, ending no later than now and not before it starts")}
  end if;
  if record_asset_ownership_period.owner_id is not null then
    v_owner := ${tryColumnType(assets, ctx.colName("assets", "owner"), "record_asset_ownership_period.owner_id")};
    if v_owner is null then
      ${h.invalid("ASSETS_OWNER_INVALID", `owner_id is not a ${owner.type} id`)}
    end if;${
      owner.references === undefined || owner.tenant === undefined
        ? ""
        : `
    if not exists (
      select 1 from ${owner.references} r where r.id = v_owner and r.${owner.tenant} = v_row.${s("tenant")}
    ) then
      ${fail("ASSETS_OWNER_NOT_FOUND", `the ${owner.type} doesn't exist in this organization`, "P0002")}
    end if;`
    }
  end if;
  if record_asset_ownership_period.ownership = 'stock' and v_owner is not null then
    ${h.invalid("ASSETS_OWNERSHIP_INVALID", "an asset in stock has no owner")}
  end if;${h.refuse("ownerships", "note", "nullif(trim(record_asset_ownership_period.note), '')", "note")}${h.refuse("ownerships", "ownerName", "nullif(trim(record_asset_ownership_period.owner_name), '')", "owner name")}
  insert into ${ownerships} (${o("tenant")}, ${o("asset")}, ${o("owner")}, ${o("ownership")}${ctx.has("ownerships", "ownerName") ? `, ${o("ownerName")}` : ""}${ctx.has("ownerships", "note") ? `, ${o("note")}` : ""}${ctx.has("ownerships", "changedBy") ? `, ${o("changedBy")}` : ""}, ${o("startedAt")}, ${o("endedAt")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, v_owner, record_asset_ownership_period.ownership${ctx.has("ownerships", "ownerName") ? `, coalesce(nullif(trim(record_asset_ownership_period.owner_name), ''), ${ownerNameOf(owner, "v_owner")})` : ""}${ctx.has("ownerships", "note") ? ", nullif(trim(record_asset_ownership_period.note), '')" : ""}${ctx.has("ownerships", "changedBy") ? ", auth.uid()" : ""}, record_asset_ownership_period.started_at, record_asset_ownership_period.ended_at)
  returning ${o("id")} into v_id;
  return jsonb_build_object('id', v_id, 'assetId', v_row.${s("id")}, 'ownerType', case when v_owner is null then null else '${owner.type}' end, 'ownerId', v_owner::text, 'ownership', record_asset_ownership_period.ownership, 'ownerName', ${ctx.has("ownerships", "ownerName") ? `(select y.${o("ownerName")} from ${ownerships} y where y.${o("id")} = v_id)` : "null"}, 'startedAt', record_asset_ownership_period.started_at, 'endedAt', record_asset_ownership_period.ended_at);
end;
$$;
${userGrant(`${record}(uuid, text, timestamptz, timestamptz, text, text, text)`)}`;
}

/**
 * `asset_ownership_history` and `assets_owned_by`. Over the typed owner they
 * read `asset_ownerships`; without it, the assignments a transfer opened (the
 * ones with an ownership). Without either they raise
 * `ASSETS_OWNERSHIP_UNSUPPORTED`.
 */
export function ownershipReadsSql(
  ctx: BlockSqlContext,
  h: Pick<AssetSqlHelpers, "assetJson" | "assetMissing" | "invalid">,
): string {
  const owner = assetOwner(ctx);
  const assets = ctx.table("assets");
  const s = (column: string): string => ctx.col("assets", column);
  const history = ctx.fn("asset_ownership_history");
  const ownedBy = ctx.fn("assets_owned_by");
  const g = (column: string): string => ctx.col("assignments", column);

  const fromAssignments =
    owner === undefined && ctx.has("assignments", "ownership");

  // With ownerAccess.history "own", a caller who reads the asset only as its
  // owner reads only the periods in which it was the owner.
  const ownPeriods = ownerReadsOwnPeriods(ctx);

  const unsupported = fail(
    "ASSETS_OWNERSHIP_UNSUPPORTED",
    "this assets table keeps no ownership history",
    "22023",
  );

  // The periods as rows of p: id, asset, owner_type, owner_id, ownership,
  // owner_name, note, changed_by, started_at and ended_at.
  const periods =
    owner === undefined
      ? fromAssignments
        ? `(select y.${g("id")} as id, y.${g("asset")} as asset, y.${g("assigneeType")} as owner_type, y.${g("assigneeId")} as owner_id, y.${g("ownership")}::text as ownership, null::text as owner_name, ${ctx.has("assignments", "note") ? `y.${g("note")}` : "null::text"} as note, ${ctx.has("assignments", "assignedBy") ? `y.${g("assignedBy")}` : "null::uuid"} as changed_by, y.${g("assignedAt")} as started_at, y.${g("releasedAt")} as ended_at from ${ctx.table("assignments")} y where y.${g("ownership")} is not null)`
        : undefined
      : `(select y.${ctx.col("ownerships", "id")} as id, y.${ctx.col("ownerships", "asset")} as asset, case when y.${ctx.col("ownerships", "owner")} is null then null else '${owner.type}' end as owner_type, y.${ctx.col("ownerships", "owner")}::text as owner_id, y.${ctx.col("ownerships", "ownership")}::text as ownership, ${ctx.has("ownerships", "ownerName") ? `y.${ctx.col("ownerships", "ownerName")}` : "null::text"} as owner_name, ${ctx.has("ownerships", "note") ? `y.${ctx.col("ownerships", "note")}` : "null::text"} as note, ${ctx.has("ownerships", "changedBy") ? `y.${ctx.col("ownerships", "changedBy")}` : "null::uuid"} as changed_by, y.${ctx.col("ownerships", "startedAt")} as started_at, y.${ctx.col("ownerships", "endedAt")} as ended_at from ${ctx.table("ownerships")} y)`;

  const periodJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.id, 'assetId', ${row}.asset, 'ownerType', ${row}.owner_type, 'ownerId', ${row}.owner_id, 'ownership', ${row}.ownership, 'ownerName', ${row}.owner_name, 'note', ${row}.note, 'changedBy', ${row}.changed_by, 'startedAt', ${row}.started_at, 'endedAt', ${row}.ended_at)`;

  // The owner filter of assets_owned_by, on the period table itself so its
  // owner index serves it.
  const ownerMatch =
    owner === undefined
      ? `y.${g("assigneeType")} = assets_owned_by.owner_type and y.${g("assigneeId")} = assets_owned_by.owner_id`
      : `y.${ctx.col("ownerships", "owner")} = ${tryColumnType(ctx.table("ownerships"), ctx.colName("ownerships", "owner"), "assets_owned_by.owner_id")}`;

  const historyBody =
    periods === undefined
      ? unsupported
      : `select * into v_row from ${assets} x where x.${s("id")} = asset_ownership_history.asset_id;
  if not found or not ${readsAsset(ctx, "v_row")} then
    ${h.assetMissing}
  end if;
  return coalesce((
    select jsonb_agg(${periodJson("z")} order by z.started_at desc, z.id)
    from (
      select p.* from ${periods} p where p.asset = v_row.${s("id")}${
        ownPeriods
          ? `
        and (${readsAssetAsMember(ctx, "v_row")} or ${ownsPeriod(ctx, "p.owner_id")})`
          : ""
      }
      order by p.started_at desc, p.id
      limit ${pageSize("asset_ownership_history.page_size", 50, 500)}
    ) z
  ), '[]'::jsonb);`;

  const ownedBody =
    periods === undefined
      ? unsupported
      : `if assets_owned_by.owner_id is null or ${
          owner === undefined
            ? "assets_owned_by.owner_type is null"
            : `assets_owned_by.owner_type is distinct from '${owner.type}' and assets_owned_by.owner_type is not null`
        } then
    ${h.invalid("ASSETS_OWNER_INVALID", owner === undefined ? "an owner needs a type and an id" : `the owner must be a ${owner.type}`)}
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.started_at desc, z.id)
    from (
      select ${h.assetJson("x")} || jsonb_build_object('period', ${periodJson("p")}) as item, p.started_at, x.${s("id")} as id
      from ${periods} p
      join ${assets} x on x.${s("id")} = p.asset
      where p.id in (
        select y.${owner === undefined ? g("id") : ctx.col("ownerships", "id")} from ${owner === undefined ? ctx.table("assignments") : ctx.table("ownerships")} y
        where ${ownerMatch}
          and y.${owner === undefined ? g("assignedAt") : ctx.col("ownerships", "startedAt")} <= v_at
          and (y.${owner === undefined ? g("releasedAt") : ctx.col("ownerships", "endedAt")} is null or y.${owner === undefined ? g("releasedAt") : ctx.col("ownerships", "endedAt")} > v_at)
      )
        and ${readsAsset(ctx, "x")}${
          ownPeriods
            ? `
        and (${readsAssetAsMember(ctx, "x")} or ${ownsPeriod(ctx, "p.owner_id")})`
            : ""
        }
      order by p.started_at desc, x.${s("id")}
      limit ${pageSize("assets_owned_by.page_size", 50, 500)}
    ) z
  ), '[]'::jsonb);`;

  return `
-- An asset's ownership periods, newest first: who owned it as what, from
-- when until when, and who recorded the change.
create or replace function ${history}(asset_id uuid, page_size integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
begin
  ${historyBody}
end;
$$;
${userGrant(`${history}(uuid, integer)`)}

-- The assets owner_id owned at a moment (default now), each with its ownership
-- period, newest period first.${owner === undefined ? " owner_type names the owner's record type." : ""}
create or replace function ${ownedBy}(owner_id text, owner_type text default null, at timestamptz default null, page_size integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_at timestamptz := coalesce(assets_owned_by.at, now());
begin
  ${ownedBody}
end;
$$;
${userGrant(`${ownedBy}(text, text, timestamptz, integer)`)}`;
}
