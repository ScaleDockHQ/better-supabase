import type { BlockSqlContext } from "../context.ts";

import { fail, userGrant } from "../shared.ts";
import { ASSET_OWNERSHIPS } from "./assets-links.ts";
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
): { readonly transferSql: string; readonly parentSql: string } {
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

  // The transfer: one statement that ends the current holder, sets the
  // ownership and opens the new holder, so the history reads as owners.
  const transferSql = ownership
    ? `
-- Moves an asset to a new owner: sets ownership (${ASSET_OWNERSHIPS.join(", ")}),
-- ends the current assignment and, with an owner, opens a new one that
-- records the ownership. Without an owner the asset is held by nobody, as
-- stock is.
create or replace function ${fn("transfer_asset")}(asset_id uuid, ownership text, owner_type text default null, owner_id text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_previous text;
begin
  select * into v_row from ${assets} x where x.${s("id")} = transfer_asset.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, assign)} then
    ${forbidden("not allowed to assign assets")}
  end if;
  if v_row.${s("status")} = 'retired' then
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
  end if;${refuse("assignments", "note", "nullif(trim(transfer_asset.note), '')", "note")}
  v_previous := v_row.${s("ownership")};
  if transfer_asset.owner_type is not null then
    ${ctx.hook("before_asset_assign", [
      ["uuid", `v_row.${s("id")}`],
      ["text", "transfer_asset.owner_type"],
      ["text", "transfer_asset.owner_id"],
    ])}
  end if;
  ${releaseOpen(`v_row.${s("id")}`)}
  if transfer_asset.owner_type is not null then
    insert into ${assignments} (${g("tenant")}, ${g("asset")}, ${g("assigneeType")}, ${g("assigneeId")}${also("assignments", "note")}${also("assignments", "ownership")}${also("assignments", "assignedBy")})
    values (${[
      `v_row.${s("tenant")}`,
      `v_row.${s("id")}`,
      "transfer_asset.owner_type",
      "transfer_asset.owner_id",
      value("assignments", "note", "nullif(trim(transfer_asset.note), '')"),
      value("assignments", "ownership", "transfer_asset.ownership"),
      value("assignments", "assignedBy", "auth.uid()"),
    ]
      .filter((item) => item !== undefined)
      .join(", ")});
  end if;
  update ${assets} x set ${s("ownership")} = transfer_asset.ownership, ${s("assigneeType")} = transfer_asset.owner_type, ${s("assigneeId")} = transfer_asset.owner_id, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${ctx.record({
    type: "asset.transferred",
    payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'kind', v_row.${s("kind")}, 'name', v_row.${s("name")}, 'status', v_row.${s("status")}, 'locationId', v_row.${s("location")}, 'assigneeType', v_row.${s("assigneeType")}, 'assigneeId', v_row.${s("assigneeId")}, 'ownership', v_row.${s("ownership")}, 'previousOwnership', v_previous)`,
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
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("transfer_asset")}(uuid, text, text, text, text)`)}`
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

  return { transferSql, parentSql };
}
