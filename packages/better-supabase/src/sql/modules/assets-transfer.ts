import type { BlockSqlContext } from "../context.ts";

import { fail, raise, userGrant } from "../shared.ts";
import { ASSET_OWNERSHIPS } from "./assets-links.ts";
import {
  assetColumn,
  assetStatus,
  holder,
  isRetired,
  setHolder,
} from "./assets-shape.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The helpers of `assetsFunctions` that the transfer and parent SQL share. */
export interface AssetSqlHelpers {
  readonly present: (table: string, logical: string) => boolean;
  readonly readsAsset: (row: string) => string;
  readonly allowed: (tenant: string, permission: string) => string;
  readonly forbidden: (message: string) => string;
  readonly invalid: (code: string, message: string) => string;
  readonly refuse: (
    table: string,
    logical: string,
    arg: string,
    thing: string,
  ) => string;
  readonly releaseOpen: (asset: string) => string;
  readonly also: (table: string, logical: string) => string;
  readonly value: (
    table: string,
    logical: string,
    expr: string,
  ) => string | undefined;
  readonly assetJson: (row: string) => string;
  readonly assetRecord: (type: string, row: string, summary: string) => string;
  readonly assetMissing: string;
}

/**
 * `transfer_asset`, which moves an asset to a new owner and records the
 * ownership in the assignment history, and `set_asset_parent`, which fits an
 * asset to another. Each is empty when the assets table lacks its column.
 */
export function assetTransferSql(
  ctx: BlockSqlContext,
  h: AssetSqlHelpers,
): {
  readonly transferSql: string;
  readonly parentSql: string;
  readonly mergeSql: string;
} {
  const assets = ctx.table("assets");
  const assignments = ctx.table("assignments");
  const s = (column: string): string => ctx.col("assets", column);
  const g = (column: string): string => ctx.col("assignments", column);
  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("assets");
  const read = ctx.permission("read", permissions.read);
  const manage = ctx.permission("manage", permissions.manage);
  const assign = ctx.permission("assign", permissions.assign);

  const {
    readsAsset,
    allowed,
    forbidden,
    invalid,
    refuse,
    releaseOpen,
    also,
    value,
    assetJson,
    assetRecord,
    assetMissing,
  } = h;

  const ownership = h.present("assets", "ownership");

  // A status read for a JSON key: the label when the app maps values.
  const statusOf = (row: string): string =>
    ctx.mapsValues("assets", "status")
      ? assetStatus(ctx, row)
      : `${row}.${s("status")}`;

  // The transfer: one statement that ends the current holder, sets the
  // ownership and opens the new holder, so the history reads as owners.
  const transferSql = ownership
    ? `
-- Moves an asset to a new owner: sets ownership (${ASSET_OWNERSHIPS.join(", ")}),
-- ends the current assignment and, with an owner, opens a new one that
-- records the ownership. Without an owner the asset is held by nobody, as
-- stock is.
create or replace function ${fn("transfer_asset")}(asset_id uuid, ownership text, owner_type text default null, owner_id text default null, note text default null, effective_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_previous text;
  v_at timestamptz := coalesce(transfer_asset.effective_at, now());
begin
  select * into v_row from ${assets} x where x.${s("id")} = transfer_asset.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, assign)} then
    ${forbidden("not allowed to assign assets")}
  end if;
  if ${isRetired(ctx, "v_row")} then
    ${fail("ASSETS_RETIRED", "a retired asset can't change owner", "55000")}
  end if;
  if transfer_asset.ownership is null or transfer_asset.ownership not in (${ASSET_OWNERSHIPS.map((value) => `'${value}'`).join(", ")}) then
    ${invalid("ASSETS_OWNERSHIP_INVALID", `ownership must be one of ${ASSET_OWNERSHIPS.join(", ")}`)}
  end if;
  if (transfer_asset.owner_type is null) <> (transfer_asset.owner_id is null)
    or (transfer_asset.owner_type is not null and (transfer_asset.owner_type !~ '^[a-z][a-z0-9_-]{0,62}$' or transfer_asset.owner_id = '')) then
    ${invalid("ASSETS_ASSIGNEE_INVALID", "an owner needs a lowercase type and an id")}
  end if;
  if transfer_asset.owner_type = 'member' and (
    transfer_asset.owner_id !~ '^[0-9a-fA-F-]{36}$'
    or not ${ctx.scope.canUser("transfer_asset.owner_id::uuid", `v_row.${s("tenant")}`, read)}
  ) then
    ${invalid("ASSETS_ASSIGNEE_INVALID", "the member can't see this organization's assets")}
  end if;
  if transfer_asset.ownership = 'stock' and transfer_asset.owner_type is not null then
    ${invalid("ASSETS_OWNERSHIP_INVALID", "an asset in stock has no owner")}
  end if;
  if v_at > now() or exists (
    select 1 from ${assignments} y where y.${g("asset")} = v_row.${s("id")} and y.${g("assignedAt")} > v_at
  ) then
    ${invalid("ASSETS_TRANSFER_DATE_INVALID", "effective_at can't be in the future or before the current owner's start")}
  end if;${refuse("assignments", "note", "nullif(trim(transfer_asset.note), '')", "note")}
  v_previous := v_row.${s("ownership")};
  ${ctx.hook("before_asset_transfer", [
    ["uuid", `v_row.${s("id")}`],
    ["text", "transfer_asset.ownership"],
    ["text", "transfer_asset.owner_type"],
    ["text", "transfer_asset.owner_id"],
  ])}
  if transfer_asset.owner_type is not null then
    ${ctx.hook("before_asset_assign", [
      ["uuid", `v_row.${s("id")}`],
      ["text", "transfer_asset.owner_type"],
      ["text", "transfer_asset.owner_id"],
    ])}
  end if;
  update ${assignments} y set ${g("releasedAt")} = v_at
    where y.${g("asset")} = v_row.${s("id")} and y.${g("releasedAt")} is null;
  if transfer_asset.owner_type is not null then
    insert into ${assignments} (${g("tenant")}, ${g("asset")}, ${g("assigneeType")}, ${g("assigneeId")}, ${g("assignedAt")}${also("assignments", "note")}${also("assignments", "ownership")}${also("assignments", "assignedBy")})
    values (${[
      `v_row.${s("tenant")}`,
      `v_row.${s("id")}`,
      "transfer_asset.owner_type",
      "transfer_asset.owner_id",
      "v_at",
      value("assignments", "note", "nullif(trim(transfer_asset.note), '')"),
      value("assignments", "ownership", "transfer_asset.ownership"),
      value("assignments", "assignedBy", "auth.uid()"),
    ]
      .filter((item) => item !== undefined)
      .join(", ")});
  end if;
  update ${assets} x set ${s("ownership")} = ${ctx.cast("assets", "ownership", "transfer_asset.ownership")}${setHolder(ctx, "transfer_asset.owner_type", "transfer_asset.owner_id")}, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${ctx.record({
    type: "asset.transferred",
    payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'kind', ${assetColumn(ctx, "v_row", "kind")}, 'name', v_row.${s("name")}, 'status', ${statusOf("v_row")}, 'locationId', ${assetColumn(ctx, "v_row", "location")}, 'assigneeType', ${holder(ctx, "v_row", "assigneeType")}, 'assigneeId', ${holder(ctx, "v_row", "assigneeId")}, 'ownership', v_row.${s("ownership")}, 'previousOwnership', v_previous, 'effectiveAt', v_at)`,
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
  if transfer_asset.owner_type is not null then
    ${ctx.hook("after_asset_assign", [["uuid", `v_row.${s("id")}`]])}
  end if;
  ${ctx.hook("after_asset_transfer", [
    ["uuid", `v_row.${s("id")}`],
    ["text", `v_row.${s("ownership")}`],
  ])}
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("transfer_asset")}(uuid, text, text, text, text, timestamptz)`)}`
    : "";

  // Fits an asset to another (a loader on a tractor) or, with null, takes it
  // off; the parts trigger keeps the tree.
  const parentSql = h.present("assets", "parent")
    ? `
-- Fits an asset to parent_id, the asset it is part of; null takes it off.
create or replace function ${fn("set_asset_parent")}(asset_id uuid, parent_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
begin
  select * into v_row from ${assets} x where x.${s("id")} = set_asset_parent.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, manage)} then
    ${forbidden("not allowed to manage assets")}
  end if;
  update ${assets} x set ${s("parent")} = set_asset_parent.parent_id, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${assetRecord("asset.updated", "v_row", "updated asset")}
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("set_asset_parent")}(uuid, uuid)`)}`
    : "";

  // Folds a duplicate into the asset that stays. Every single-column foreign
  // key that points at the assets table moves, the app's own tables included,
  // so history, readings and links follow; a unique clash stops the merge.
  const mergeSql = `
-- Merges drop_id into keep_id: every row that points at drop_id through a
-- foreign key moves to keep_id, drop_id's open assignment ends, and drop_id is
-- deleted. A unique clash (the same identifier on both) fails with
-- ASSETS_MERGE_CONFLICT and changes nothing; resolve it and run it again.
create or replace function ${fn("merge_assets")}(keep_id uuid, drop_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_keep ${assets}%rowtype;
  v_drop ${assets}%rowtype;
  v_ref record;
  v_moved jsonb := '{}'::jsonb;
  v_count bigint;
begin
  if merge_assets.keep_id = merge_assets.drop_id then
    ${invalid("ASSETS_MERGE_SAME", "an asset can't merge into itself")}
  end if;
  select * into v_keep from ${assets} x where x.${s("id")} = merge_assets.keep_id for update;
  if not found or not ${readsAsset("v_keep")} then
    ${assetMissing}
  end if;
  select * into v_drop from ${assets} x where x.${s("id")} = merge_assets.drop_id for update;
  if not found or not ${readsAsset("v_drop")} or v_drop.${s("tenant")} is distinct from v_keep.${s("tenant")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_keep.${s("tenant")}`, manage)} then
    ${forbidden("not allowed to manage assets")}
  end if;
  ${releaseOpen(`v_drop.${s("id")}`)}${
    ctx.option("owner") === undefined
      ? ""
      : `
  update ${ctx.table("ownerships")} y set ${ctx.col("ownerships", "endedAt")} = now()
    where y.${ctx.col("ownerships", "asset")} = v_drop.${s("id")} and y.${ctx.col("ownerships", "endedAt")} is null;`
  }
  for v_ref in
    select n.nspname as schema_name, c.relname as table_name, a.attname as column_name
    from pg_catalog.pg_constraint k
    join pg_catalog.pg_class c on c.oid = k.conrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    join pg_catalog.pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
    where k.contype = 'f' and k.confrelid = '${assets}'::regclass and cardinality(k.conkey) = 1
    order by 1, 2, 3
  loop
    begin
      execute format('update %I.%I set %I = $1 where %I = $2', v_ref.schema_name, v_ref.table_name, v_ref.column_name, v_ref.column_name)
        using v_keep.${s("id")}, v_drop.${s("id")};
    exception when unique_violation then
      ${raise("%.% holds the same unique value for both assets", "PT409", "ASSETS_MERGE_CONFLICT", "v_ref.table_name", "v_ref.column_name")}
    end;
    get diagnostics v_count = row_count;
    if v_count > 0 then
      v_moved := v_moved || jsonb_build_object(v_ref.table_name || '.' || v_ref.column_name, v_count);
    end if;
  end loop;
  delete from ${assets} x where x.${s("id")} = v_drop.${s("id")};
  update ${assets} x set ${s("updatedAt")} = now() where x.${s("id")} = v_keep.${s("id")} returning * into v_keep;
  ${ctx.record({
    type: "asset.merged",
    payload: `jsonb_build_object('organizationId', v_keep.${s("tenant")}, 'id', v_keep.${s("id")}, 'kind', ${assetColumn(ctx, "v_keep", "kind")}, 'name', v_keep.${s("name")}, 'status', ${statusOf("v_keep")}, 'locationId', ${assetColumn(ctx, "v_keep", "location")}, 'assigneeType', ${holder(ctx, "v_keep", "assigneeType")}, 'assigneeId', ${holder(ctx, "v_keep", "assigneeId")}, 'droppedId', v_drop.${s("id")}, 'droppedName', v_drop.${s("name")}, 'moved', v_moved)`,
    subject: `'assets/' || v_keep.${s("id")}::text`,
    tenant: `v_keep.${s("tenant")}`,
    audit: {
      category: "data",
      targetType: "asset",
      recordId: `v_keep.${s("id")}::text`,
      targetLabel: `v_keep.${s("name")}`,
      summary: "'merged asset'",
    },
  })}
  return ${assetJson("v_keep")} || jsonb_build_object('moved', v_moved);
end;
$$;
${userGrant(`${fn("merge_assets")}(uuid, uuid)`)}`;

  return { transferSql, parentSql, mergeSql };
}
