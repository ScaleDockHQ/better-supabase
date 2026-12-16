/* oxlint-disable eslint/max-lines -- optional locations, the lending columns and acknowledge_asset_assignment add 191 lines past the limit. 1 finding. */
import type { BlockSqlContext } from "../context.ts";

import {
  filterAny,
  filterFlag,
  filterHasInvalid,
  filterSet,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, pageSize, SERVICE_CALLER, userGrant } from "../shared.ts";
import {
  bookValueJson,
  depreciationJson,
  depreciationPatch,
} from "./assets-depreciation.ts";
import { bookingResourceLink, lineLinks, taskLink } from "./assets-links.ts";
import {
  assetOwner,
  assetOwnerAccess,
  ownsAsset,
} from "./assets-owner-option.ts";
import { ownerTransferSql, ownershipReadsSql } from "./assets-owner.ts";
import {
  assetStatus,
  hasLocations,
  holdsPair,
  holder,
  isRetired,
  nestsLocations,
  placesAssets,
  readsAsset as readsAssetRow,
  setHolder,
} from "./assets-shape.ts";
import { assetTransferSql } from "./assets-transfer.ts";
import { keysetBefore } from "./keyset.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys of an asset's links for order, invoice and quote lines. */
const LINE_KEYS = ["orderLines", "invoiceLines", "quoteLines"] as const;

/** Whether the module stores points and areas as PostGIS geography (ADR 0066). */
export const assetsPostgis = (ctx: BlockSqlContext): boolean =>
  ctx.flag("postgis", false);

/** `geography` qualified with the schema PostGIS is installed in. */
export const GEOGRAPHY = "extensions.geography";

/** A geography point from latitude and longitude columns or expressions. */
export const geographyPoint = (latitude: string, longitude: string): string =>
  `extensions.st_setsrid(extensions.st_makepoint(${longitude}, ${latitude}), 4326)::${GEOGRAPHY}`;

/**
 * Whether `table` has both coordinate columns. The app maps them to `null`
 * together; one without the other turns coordinates off.
 */
export const hasCoordinates = (
  ctx: BlockSqlContext,
  table: "locations" | "assets",
): boolean => ctx.has(table, "latitude") && ctx.has(table, "longitude");

/** The great-circle distance in meters between two points (haversine). */
const haversine = (
  lat1: string,
  lng1: string,
  lat2: string,
  lng2: string,
): string =>
  `(2 * 6371008.8 * asin(least(1, sqrt(power(sin(radians(${lat2} - ${lat1}) / 2), 2) + cos(radians(${lat1})) * cos(radians(${lat2})) * power(sin(radians(${lng2} - ${lng1}) / 2), 2)))))`;

/** The assets module's functions. */
export function assetsFunctions(ctx: BlockSqlContext): string {
  const locations = ctx.table("locations");
  const assets = ctx.table("assets");
  const assignments = ctx.table("assignments");
  const l = (column: string): string => ctx.col("locations", column);
  const s = (column: string): string => ctx.col("assets", column);
  const g = (column: string): string => ctx.col("assignments", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const permissions = moduleOperations("assets");
  const read = ctx.permission("read", permissions.read);
  const manage = ctx.permission("manage", permissions.manage);
  const assign = ctx.permission("assign", permissions.assign);
  const postgis = assetsPostgis(ctx);
  const placed = hasCoordinates(ctx, "locations");
  const tracked = hasCoordinates(ctx, "assets");
  const located = hasLocations(ctx);
  const nested = nestsLocations(ctx);
  const placesAt = placesAssets(ctx);
  const kinded = ctx.has("assets", "kind");
  const owner = assetOwner(ctx);
  const ownerUpdates = assetOwnerAccess(ctx)?.update === true;
  const archives = located && ctx.has("locations", "archivedAt");

  // Whether a logical column is there; coordinates count only as a pair.
  const present = (table: string, logical: string): boolean =>
    logical === "latitude" || logical === "longitude"
      ? hasCoordinates(ctx, table === "locations" ? "locations" : "assets")
      : ctx.has(table, logical);

  // A column of row, or null when the app maps it to null.
  const or = (table: string, row: string, logical: string): string =>
    present(table, logical) ? `${row}.${ctx.col(table, logical)}` : "null";

  // ", <column>" for an insert's column list, when the column exists.
  const also = (table: string, logical: string): string =>
    present(table, logical) ? `, ${ctx.col(table, logical)}` : "";

  // value when the column exists, for lines().
  const value = (
    table: string,
    logical: string,
    expr: string,
  ): string | undefined => (present(table, logical) ? expr : undefined);

  // The values of an insert, the present ones of each group on a line.
  const lines = (...groups: readonly (string | undefined)[][]): string =>
    groups
      .map((group) => group.filter((item) => item !== undefined).join(", "))
      .filter((line) => line !== "")
      .join(",\n    ");

  // Refuses a non-null argument for a column the app maps to null.
  const refuse = (
    table: string,
    logical: string,
    arg: string,
    thing: string,
  ): string =>
    present(table, logical)
      ? ""
      : `\n  if ${arg} is not null then
    ${fail(`ASSETS_${thing.toUpperCase().replaceAll(" ", "_")}_UNSUPPORTED`, `this ${table} table has no ${thing} column`, "22023")}
  end if;`;

  // Refuses a non-null patch key for a column the app maps to null.
  const refusePatch = (
    table: string,
    logical: string,
    patch: string,
    key: string,
    thing: string,
  ): string =>
    refuse(
      table,
      logical,
      `nullif(${patch} -> '${key}', 'null'::jsonb)`,
      thing,
    );

  // ",\n    column = case when patch ? key then value else x.column end",
  // when the column exists.
  const patchSet = (
    table: string,
    logical: string,
    patch: string,
    key: string,
    expr: string,
  ): string =>
    present(table, logical)
      ? `\n    ${ctx.col(table, logical)} = case when ${patch} ? '${key}' then ${expr} else x.${ctx.col(table, logical)} end,`
      : "";

  // A status read compared with text, as the block's label.
  const status = (row: string): string => assetStatus(ctx, row);

  // A status read for a JSON key: the label when the app maps values.
  const statusOf = (row: string): string =>
    ctx.mapsValues("assets", "status")
      ? assetStatus(ctx, row)
      : `${row}.${s("status")}`;

  // A location that is not archived, when the table archives them.
  const open = (row: string): string =>
    archives ? ` and ${row}.${l("archivedAt")} is null` : "";

  const bookingLink = bookingResourceLink(ctx);
  const bookings = bookingLink?.own;
  const itemLink = taskLink(ctx);
  const tasks = itemLink?.own;
  // The link columns; read only where their target is installed.
  const bookingColumn = bookingLink?.column ?? "";
  const itemColumn = itemLink?.column ?? "";

  const salesLines = lineLinks(ctx);

  const targetNames = [
    ...(bookings ? ["booking_resource"] : []),
    ...(tasks ? ["task"] : []),
    ...salesLines.map((line) => line.type),
  ].join(", ");

  const allowed = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const readsLocation = (row: string): string =>
    allowed(`${row}.${l("tenant")}`, read);

  const readsAsset = (row: string): string => readsAssetRow(ctx, row);

  const forbidden = (message: string): string =>
    fail("ASSETS_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const targetMissing = fail(
    "ASSETS_LINK_TARGET_NOT_FOUND",
    "the record to link doesn't exist",
    "P0002",
  );

  const locationMissing = fail(
    "ASSETS_LOCATION_NOT_FOUND",
    "location not found",
    "P0002",
  );

  const assetMissing = fail("ASSETS_NOT_FOUND", "asset not found", "P0002");

  const archiveUnsupported = fail(
    "ASSETS_ARCHIVE_UNSUPPORTED",
    "this locations table has no archived_at column",
    "22023",
  );

  const needsPostgis = fail(
    "ASSETS_POSTGIS_REQUIRED",
    "areas need blocks.assets.options.postgis",
    "55000",
  );

  // RFC 7946 section 3.1.6: exterior rings counterclockwise, holes clockwise.
  const area = (geojson: string): string =>
    `extensions.st_forcepolygonccw(extensions.st_multi(extensions.st_setsrid(extensions.st_geomfromgeojson(${geojson}::text), 4326)))::extensions.geography`;

  // An area must be a valid Polygon or MultiPolygon: closed rings that don't
  // cross themselves (ST_IsValid).
  const checkArea = (geojson: string): string => `
  if ${geojson} is not null and jsonb_typeof(${geojson}) <> 'null' and (
    coalesce(${geojson} ->> 'type', '') not in ('Polygon', 'MultiPolygon')
    or not extensions.st_isvalid(extensions.st_geomfromgeojson((${geojson})::text))
  ) then
    ${invalid("ASSETS_GEOMETRY_INVALID", "area must be a valid GeoJSON Polygon or MultiPolygon")}
  end if;`;

  const locationJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${l("id")}, 'organizationId', ${row}.${l("tenant")}, 'parentId', ${or("locations", row, "parent")}, 'kind', ${row}.${l("kind")}, 'name', ${row}.${l("name")}, 'code', ${or("locations", row, "code")}, 'address', ${or("locations", row, "address")}, 'latitude', ${or("locations", row, "latitude")}, 'longitude', ${or("locations", row, "longitude")}, 'area', ${postgis ? `extensions.st_asgeojson(extensions.st_forcepolygonccw(${row}.area::extensions.geometry))::jsonb` : "null::jsonb"}, 'metadata', ${or("locations", row, "metadata")}, 'archivedAt', ${or("locations", row, "archivedAt")}, 'createdAt', ${row}.${l("createdAt")}, 'updatedAt', ${row}.${l("updatedAt")})`;

  const assetJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'locationId', ${or("assets", row, "location")}, 'parentId', ${or("assets", row, "parent")}, 'kind', ${or("assets", row, "kind")}, 'name', ${row}.${s("name")}, 'tag', ${or("assets", row, "tag")}, 'serialNumber', ${or("assets", row, "serial")}, 'ownership', ${or("assets", row, "ownership")}, 'status', ${statusOf(row)}, 'assigneeType', ${holder(ctx, row, "assigneeType")}, 'assigneeId', ${holder(ctx, row, "assigneeId")},${owner === undefined ? "" : ` 'ownerId', ${row}.${s("owner")},`} 'latitude', ${or("assets", row, "latitude")}, 'longitude', ${or("assets", row, "longitude")}, 'metadata', ${or("assets", row, "metadata")}, 'retiredAt', ${or("assets", row, "retiredAt")}, 'createdBy', ${or("assets", row, "createdBy")}, 'createdAt', ${row}.${s("createdAt")}, 'updatedAt', ${row}.${s("updatedAt")})${depreciationJson(ctx, row)}`;

  const createdKeys = [
    { expr: `x.${s("createdAt")}`, dir: "desc", type: "timestamptz" },
    { expr: `x.${s("id")}`, dir: "desc", type: "uuid" },
  ] as const;

  const searched = [
    `x.${s("name")} ilike v_search`,
    ...(ctx.has("assets", "tag") ? [`x.${s("tag")} ilike v_search`] : []),
    ...(ctx.has("assets", "serial") ? [`x.${s("serial")} ilike v_search`] : []),
  ].join(" or ");

  const pageList = {
    name: "page_assets",
    from: assets,
    alias: "x",
    where: [
      `x.${s("tenant")} = page_assets.tenant`,
      ...(kinded ? [filterAny("kind", `x.${s("kind")}`)] : []),
      filterAny("status", status("x")),
      filterAny("assigneeType", holder(ctx, "x", "assigneeType")),
      filterAny("assigneeId", holder(ctx, "x", "assigneeId")),
      ...(owner === undefined
        ? []
        : [filterAny("ownerId", `x.${s("owner")}::text`)]),
      ...(placesAt
        ? [
            nested
              ? `(not ${filterSet("locationId")} or x.${s("location")} in (
        with recursive below as (
          select y.${l("id")} as id, 0 as depth from ${locations} y where ${filterAny("locationId", `y.${l("id")}`, "uuid")}
          union all
          select y.${l("id")}, below.depth + 1 from ${locations} y join below on y.${l("parent")} = below.id
          where ${filterFlag("includeSublocations")} and below.depth < 64
        )
        select below.id from below))`
              : filterAny("locationId", `x.${s("location")}`, "uuid"),
          ]
        : []),
      `(v_search is null or ${searched})`,
      readsAsset("x"),
    ],
    keys: createdKeys,
    sorts: {
      createdAt: createdKeys,
      name: [
        { expr: `x.${s("name")}`, dir: "asc", type: "text" },
        { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: kinded
      ? { status: status("x"), kind: `x.${s("kind")}` }
      : { status: status("x") },
    rowJson: assetJson("x"),
    invalid: (message: string): string => invalid("ASSETS_INVALID", message),
  } as const;

  const assignmentJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${g("id")}, 'assetId', ${row}.${g("asset")}, 'assigneeType', ${row}.${g("assigneeType")}, 'assigneeId', ${row}.${g("assigneeId")}, 'note', ${or("assignments", row, "note")}, 'ownership', ${or("assignments", row, "ownership")}, 'assignedBy', ${or("assignments", row, "assignedBy")}, 'assignedAt', ${row}.${g("assignedAt")}, 'releasedAt', ${row}.${g("releasedAt")}, 'expectedReturnOn', ${or("assignments", row, "expectedReturnOn")}, 'conditionOut', ${or("assignments", row, "conditionOut")}, 'conditionIn', ${or("assignments", row, "conditionIn")}, 'acknowledgedAt', ${or("assignments", row, "acknowledgedAt")})`;

  const locationRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${l("tenant")}, 'id', ${row}.${l("id")}, 'kind', ${row}.${l("kind")}, 'name', ${row}.${l("name")}, 'parentId', ${or("locations", row, "parent")})`,
      subject: `'asset-locations/' || ${row}.${l("id")}::text`,
      tenant: `${row}.${l("tenant")}`,
      audit: {
        category: "data",
        targetType: "asset_location",
        recordId: `${row}.${l("id")}::text`,
        targetLabel: `${row}.${l("name")}`,
        summary: `'${summary}'`,
      },
    });

  const assetRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${s("tenant")}, 'id', ${row}.${s("id")}, 'kind', ${or("assets", row, "kind")}, 'name', ${row}.${s("name")}, 'status', ${statusOf(row)}, 'locationId', ${or("assets", row, "location")}, 'assigneeType', ${holder(ctx, row, "assigneeType")}, 'assigneeId', ${holder(ctx, row, "assigneeId")})`,
      subject: `'assets/' || ${row}.${s("id")}::text`,
      tenant: `${row}.${s("tenant")}`,
      audit: {
        category: "data",
        targetType: "asset",
        recordId: `${row}.${s("id")}::text`,
        targetLabel: `${row}.${s("name")}`,
        summary: `'${summary}'`,
      },
    });

  const checkLocation = (tenant: string, location: string): string =>
    placesAt
      ? `if ${location} is not null and not exists (
    select 1 from ${locations} y where y.${l("id")} = ${location} and y.${l("tenant")} = ${tenant}${open("y")}
  ) then
    ${locationMissing}
  end if;`
      : "";

  const releaseOpen = (asset: string): string =>
    `update ${assignments} y set ${g("releasedAt")} = now()
    where y.${g("asset")} = ${asset} and y.${g("releasedAt")} is null;`;

  const pathOf = (location: string): string =>
    nested
      ? `coalesce((
    with recursive up as (
      select y.${l("id")} as id, y.${l("parent")} as parent, y.${l("kind")} as kind, y.${l("name")} as name, 0 as depth from ${locations} y where y.${l("id")} = ${location}
      union all
      select y.${l("id")}, y.${l("parent")}, y.${l("kind")}, y.${l("name")}, up.depth + 1 from ${locations} y join up on y.${l("id")} = up.parent where up.depth < 64
    )
    select jsonb_agg(jsonb_build_object('id', up.id, 'kind', up.kind, 'name', up.name) order by up.depth desc) from up
  ), '[]'::jsonb)`
      : `coalesce((select jsonb_build_array(jsonb_build_object('id', y.${l("id")}, 'kind', y.${l("kind")}, 'name', y.${l("name")})) from ${locations} y where y.${l("id")} = ${location}), '[]'::jsonb)`;

  const links = (asset: string): string => {
    const parts = [
      bookings
        ? `'bookingResources', coalesce((select jsonb_agg(jsonb_build_object('id', y.${bookings.col("resources", "id")}, 'name', y.${bookings.col("resources", "name")}) order by y.${bookings.col("resources", "name")}) from ${bookings.table("resources")} y where y.${bookingColumn} = ${asset}), '[]'::jsonb)`
        : `'bookingResources', '[]'::jsonb`,
      tasks
        ? `'tasks', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'title', z.title) order by z.created_at desc) from (select y.${tasks.col("items", "id")} as id, y.${tasks.col("items", "title")} as title, y.${tasks.col("items", "createdAt")} as created_at from ${tasks.table("items")} y where y.${itemColumn} = ${asset} and y.${tasks.col("items", "closedAt")} is null order by y.${tasks.col("items", "createdAt")} desc limit 50) z), '[]'::jsonb)`
        : `'tasks', '[]'::jsonb`,
      ...LINE_KEYS.map((key) => {
        const line = salesLines.find((item) => item.key === key);

        return line === undefined
          ? `'${key}', '[]'::jsonb`
          : `'${key}', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'documentId', z.document)) from (select y.${line.id} as id, y.${line.document} as document from ${line.table} y where y.${line.column} = ${asset} order by y.${line.id} limit 50) z), '[]'::jsonb)`;
      }),
    ];

    return `jsonb_build_object(${parts.join(", ")})`;
  };

  const linkTargets = [
    ...salesLines.map(
      (line) => `when '${line.type}' then
    select y.${line.tenant} into v_tenant from ${line.table} y where y.${line.id} = set_asset_link.target_id;`,
    ),
    bookings
      ? `when 'booking_resource' then
    select y.${bookings.col("resources", "tenant")} into v_tenant from ${bookings.table("resources")} y where y.${bookings.col("resources", "id")} = set_asset_link.target_id;`
      : "",
    tasks
      ? `when 'task' then
    select y.${tasks.col("items", "tenant")} into v_tenant from ${tasks.table("items")} y where y.${tasks.col("items", "id")} = set_asset_link.target_id;`
      : "",
  ].filter((part) => part !== "");

  const linkWrites = [
    ...salesLines.map(
      (line) => `if set_asset_link.target_type = '${line.type}' then
    update ${line.table} y set ${line.column} = set_asset_link.asset_id where y.${line.id} = set_asset_link.target_id;
  end if;`,
    ),
    bookings
      ? `if set_asset_link.target_type = 'booking_resource' then
    update ${bookings.table("resources")} y set ${bookingColumn} = set_asset_link.asset_id where y.${bookings.col("resources", "id")} = set_asset_link.target_id;
  end if;`
      : "",
    tasks
      ? `if set_asset_link.target_type in ('task') then
    update ${tasks.table("items")} y set ${itemColumn} = set_asset_link.asset_id where y.${tasks.col("items", "id")} = set_asset_link.target_id;
  end if;`
      : "",
  ].filter((part) => part !== "");

  const helpers = {
    present,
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
  };

  const shared = assetTransferSql(ctx, helpers);
  const { parentSql, mergeSql } = shared;

  const transferSql =
    owner !== undefined && ctx.has("assets", "ownership")
      ? ownerTransferSql(ctx, owner, helpers)
      : shared.transferSql;

  const ownershipSql = ownershipReadsSql(ctx, helpers);

  const near = (row: string, table: "locations" | "assets"): string => {
    const col = table === "locations" ? l : s;

    return postgis
      ? `extensions.st_dwithin(${row}.point, v_point, assets_near.radius_meters)`
      : `${row}.${col("latitude")} between assets_near.latitude - v_dlat and assets_near.latitude + v_dlat
        and ${row}.${col("longitude")} between assets_near.longitude - v_dlng and assets_near.longitude + v_dlng
        and ${haversine("assets_near.latitude", "assets_near.longitude", `${row}.${col("latitude")}`, `${row}.${col("longitude")}`)} <= assets_near.radius_meters`;
  };

  const distance = (row: string, table: "locations" | "assets"): string => {
    const col = table === "locations" ? l : s;

    return postgis
      ? `extensions.st_distance(${row}.point, v_point)`
      : haversine(
          "assets_near.latitude",
          "assets_near.longitude",
          `${row}.${col("latitude")}`,
          `${row}.${col("longitude")}`,
        );
  };

  const locationArgs = `${idType}, text, text, uuid, text, jsonb, double precision, double precision, jsonb, jsonb`;
  const assetArgs = `${idType}, text, text, uuid, text, text, double precision, double precision, jsonb`;
  const bookValue = depreciationPatch(ctx, "update_asset.patch");
  const listArgs = `${idType}, uuid, boolean, text, text, text, text, text, timestamptz, uuid, integer`;

  const acknowledges = present("assignments", "acknowledgedAt");

  const acknowledgeSql = `
-- The holder confirms they received the asset: sets acknowledged_at on the
-- open assignment once. The member who holds it, or a member who may assign
-- assets, can acknowledge it.
-- @bsb-human-only
create or replace function ${fn("acknowledge_asset_assignment")}(asset_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_assignment ${assignments}%rowtype;
begin
  ${
    acknowledges
      ? `select * into v_row from ${assets} x where x.${s("id")} = acknowledge_asset_assignment.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  ${loadRecord(
    `select * into v_assignment from ${assignments} y where y.${g("asset")} = v_row.${s("id")} and y.${g("releasedAt")} is null for update;`,
    fail("ASSETS_NOT_ASSIGNED", "the asset isn't assigned to anyone", "55000"),
    `if not (
    (v_assignment.${g("assigneeType")} = 'member' and coalesce(v_assignment.${g("assigneeId")} = auth.uid()::text, false))
    or ${allowed(`v_row.${s("tenant")}`, assign)}
  ) then
    ${forbidden("only the holder or a member who may assign assets can acknowledge")}
  end if;`,
  )}
  if v_assignment.${g("acknowledgedAt")} is null then
    update ${assignments} y set ${g("acknowledgedAt")} = now()
      where y.${g("id")} = v_assignment.${g("id")}
      returning * into v_assignment;
    ${ctx.record({
      type: "asset.acknowledged",
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'kind', ${or("assets", "v_row", "kind")}, 'name', v_row.${s("name")}, 'status', ${statusOf("v_row")}, 'locationId', ${or("assets", "v_row", "location")}, 'assigneeType', v_assignment.${g("assigneeType")}, 'assigneeId', v_assignment.${g("assigneeId")}, 'assignmentId', v_assignment.${g("id")}, 'acknowledgedAt', v_assignment.${g("acknowledgedAt")})`,
      subject: `'assets/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "data",
        targetType: "asset",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `v_row.${s("name")}`,
        summary: "'acknowledged asset'",
      },
    })}
  end if;
  return ${assignmentJson("v_assignment")};`
      : fail(
          "ASSETS_ACKNOWLEDGEMENT_UNSUPPORTED",
          "this assignments table has no acknowledged_at column",
          "22023",
        )
  }
end;
$$;
${userGrant(`${fn("acknowledge_asset_assignment")}(uuid)`)}`;

  const locationSql = `-- Adds a location (a site, building, floor, unit or room) under parent_id,
-- or at the top when it is null. area is GeoJSON and needs the postgis option.
create or replace function ${fn("create_asset_location")}(tenant ${idType}, kind text, name text, parent_id uuid default null, code text default null, address jsonb default null, latitude double precision default null, longitude double precision default null, area jsonb default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${locations}%rowtype;
begin
  if not ${allowed("create_asset_location.tenant", manage)} then
    ${forbidden("not allowed to manage locations")}
  end if;
  ${postgis ? checkArea("create_asset_location.area") : `if create_asset_location.area is not null then\n    ${needsPostgis}\n  end if;`}${refuse("locations", "parent", "create_asset_location.parent_id", "parent")}${refuse("locations", "code", "create_asset_location.code", "code")}${refuse("locations", "address", "create_asset_location.address", "address")}${refuse("locations", "latitude", "coalesce(create_asset_location.latitude, create_asset_location.longitude)", "coordinates")}${refuse("locations", "metadata", "create_asset_location.metadata", "metadata")}${
    ctx.has("locations", "code")
      ? `
  if create_asset_location.code is not null and exists (
    select 1 from ${locations} x where x.${l("tenant")} = create_asset_location.tenant and x.${l("code")} = create_asset_location.code
  ) then
    ${fail("ASSETS_CODE_TAKEN", "a location with this code already exists", "23505")}
  end if;`
      : ""
  }
  insert into ${locations} (${l("tenant")}${also("locations", "parent")}, ${l("kind")}, ${l("name")}${also("locations", "code")}${also("locations", "address")}${also("locations", "latitude")}${also("locations", "longitude")}${postgis ? ", area" : ""}${also("locations", "metadata")})
  values (${lines(
    [
      "create_asset_location.tenant",
      value("locations", "parent", "create_asset_location.parent_id"),
      ctx.cast("locations", "kind", "create_asset_location.kind"),
      "trim(create_asset_location.name)",
    ],
    [
      value("locations", "code", "create_asset_location.code"),
      value(
        "locations",
        "address",
        "coalesce(create_asset_location.address, '{}'::jsonb)",
      ),
      value("locations", "latitude", "create_asset_location.latitude"),
    ],
    [
      value("locations", "longitude", "create_asset_location.longitude"),
      postgis
        ? `case when create_asset_location.area is null then null else ${area("create_asset_location.area")} end`
        : undefined,
      value(
        "locations",
        "metadata",
        "coalesce(create_asset_location.metadata, '{}'::jsonb)",
      ),
    ],
  )})
  returning * into v_row;
  ${locationRecord("asset_location.created", "v_row", "created location")}
  return ${locationJson("v_row")};
end;
$$;
${userGrant(`${fn("create_asset_location")}(${locationArgs})`)}

-- Changes the keys patch names: kind, name, parentId, code, address,
-- latitude, longitude, area and metadata. A null value clears an optional key.
create or replace function ${fn("update_asset_location")}(location_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${locations}%rowtype;
begin
  select * into v_row from ${locations} x where x.${l("id")} = update_asset_location.location_id for update;
  if not found or not ${readsLocation("v_row")} then
    ${locationMissing}
  end if;
  if not ${allowed(`v_row.${l("tenant")}`, manage)} then
    ${forbidden("not allowed to manage locations")}
  end if;
  if jsonb_typeof(update_asset_location.patch) is distinct from 'object' then
    ${invalid("ASSETS_PATCH_INVALID", "patch must be an object")}
  end if;
  ${postgis ? checkArea("(update_asset_location.patch -> 'area')") : `if update_asset_location.patch ? 'area' and jsonb_typeof(update_asset_location.patch -> 'area') <> 'null' then\n    ${needsPostgis}\n  end if;`}${refusePatch("locations", "parent", "update_asset_location.patch", "parentId", "parent")}${refusePatch("locations", "code", "update_asset_location.patch", "code", "code")}${refusePatch("locations", "address", "update_asset_location.patch", "address", "address")}${refuse("locations", "latitude", "coalesce(nullif(update_asset_location.patch -> 'latitude', 'null'::jsonb), nullif(update_asset_location.patch -> 'longitude', 'null'::jsonb))", "coordinates")}${refusePatch("locations", "metadata", "update_asset_location.patch", "metadata", "metadata")}${
    ctx.has("locations", "code")
      ? `
  if update_asset_location.patch ? 'code' and update_asset_location.patch ->> 'code' is not null and exists (
    select 1 from ${locations} x where x.${l("tenant")} = v_row.${l("tenant")} and x.${l("code")} = update_asset_location.patch ->> 'code' and x.${l("id")} <> v_row.${l("id")}
  ) then
    ${fail("ASSETS_CODE_TAKEN", "a location with this code already exists", "23505")}
  end if;`
      : ""
  }
  update ${locations} x set
    ${l("kind")} = case when update_asset_location.patch ? 'kind' then ${ctx.cast("locations", "kind", "update_asset_location.patch ->> 'kind'")} else x.${l("kind")} end,
    ${l("name")} = case when update_asset_location.patch ? 'name' then trim(update_asset_location.patch ->> 'name') else x.${l("name")} end,${patchSet("locations", "parent", "update_asset_location.patch", "parentId", "(update_asset_location.patch ->> 'parentId')::uuid")}${patchSet("locations", "code", "update_asset_location.patch", "code", "update_asset_location.patch ->> 'code'")}${patchSet("locations", "address", "update_asset_location.patch", "address", "coalesce(nullif(update_asset_location.patch -> 'address', 'null'::jsonb), '{}'::jsonb)")}${patchSet("locations", "latitude", "update_asset_location.patch", "latitude", "(update_asset_location.patch ->> 'latitude')::double precision")}${patchSet("locations", "longitude", "update_asset_location.patch", "longitude", "(update_asset_location.patch ->> 'longitude')::double precision")}${postgis ? `\n    area = case when update_asset_location.patch ? 'area' then case when jsonb_typeof(update_asset_location.patch -> 'area') = 'null' then null else ${area("(update_asset_location.patch -> 'area')")} end else x.area end,` : ""}${patchSet("locations", "metadata", "update_asset_location.patch", "metadata", "coalesce(nullif(update_asset_location.patch -> 'metadata', 'null'::jsonb), '{}'::jsonb)")}
    ${l("updatedAt")} = now()
  where x.${l("id")} = v_row.${l("id")}
  returning * into v_row;
  ${locationRecord("asset_location.updated", "v_row", "updated location")}
  return ${locationJson("v_row")};
end;
$$;
${userGrant(`${fn("update_asset_location")}(uuid, jsonb)`)}

-- Archives a location with no open sublocations and no assets in service.
create or replace function ${fn("archive_asset_location")}(location_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${locations}%rowtype;
begin
  select * into v_row from ${locations} x where x.${l("id")} = archive_asset_location.location_id for update;
  if not found or not ${readsLocation("v_row")} then
    ${locationMissing}
  end if;
  if not ${allowed(`v_row.${l("tenant")}`, manage)} then
    ${forbidden("not allowed to manage locations")}
  end if;
  ${
    archives
      ? `${
          [
            nested
              ? `exists (select 1 from ${locations} y where y.${l("parent")} = v_row.${l("id")} and y.${l("archivedAt")} is null)`
              : undefined,
            placesAt
              ? `exists (select 1 from ${assets} y where y.${s("location")} = v_row.${l("id")} and ${isRetired(ctx, "y", true)})`
              : undefined,
          ].some((check) => check !== undefined)
            ? `if ${[
                nested
                  ? `exists (select 1 from ${locations} y where y.${l("parent")} = v_row.${l("id")} and y.${l("archivedAt")} is null)`
                  : undefined,
                placesAt
                  ? `exists (select 1 from ${assets} y where y.${s("location")} = v_row.${l("id")} and ${isRetired(ctx, "y", true)})`
                  : undefined,
              ]
                .filter((check) => check !== undefined)
                .join("\n    or ")} then
    ${fail("ASSETS_LOCATION_IN_USE", "move or archive the sublocations and assets of this location first", "55000")}
  end if;
  `
            : ""
        }if v_row.${l("archivedAt")} is null then
    update ${locations} x set ${l("archivedAt")} = now(), ${l("updatedAt")} = now()
      where x.${l("id")} = v_row.${l("id")}
      returning * into v_row;
    ${locationRecord("asset_location.archived", "v_row", "archived location")}
  end if;`
      : archiveUnsupported
  }
  return ${locationJson("v_row")};
end;
$$;
${userGrant(`${fn("archive_asset_location")}(uuid)`)}

-- Restores an archived location, unless its parent is still archived.
create or replace function ${fn("restore_asset_location")}(location_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${locations}%rowtype;
begin
  select * into v_row from ${locations} x where x.${l("id")} = restore_asset_location.location_id for update;
  if not found or not ${readsLocation("v_row")} then
    ${locationMissing}
  end if;
  if not ${allowed(`v_row.${l("tenant")}`, manage)} then
    ${forbidden("not allowed to manage locations")}
  end if;
  ${
    archives
      ? `if v_row.${l("archivedAt")} is not null then${
          nested
            ? `
    if v_row.${l("parent")} is not null and exists (select 1 from ${locations} y where y.${l("id")} = v_row.${l("parent")} and y.${l("archivedAt")} is not null) then
      ${fail("ASSETS_LOCATION_IN_USE", "restore the parent location first", "55000")}
    end if;`
            : ""
        }
    update ${locations} x set ${l("archivedAt")} = null, ${l("updatedAt")} = now()
      where x.${l("id")} = v_row.${l("id")}
      returning * into v_row;
    ${locationRecord("asset_location.restored", "v_row", "restored location")}
  end if;`
      : archiveUnsupported
  }
  return ${locationJson("v_row")};
end;
$$;
${userGrant(`${fn("restore_asset_location")}(uuid)`)}

-- A location with its path from the top (path ends with the location itself)
-- and how many sublocations and assets it holds.
create or replace function ${fn("get_asset_location")}(location_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${locations}%rowtype;
begin
  select * into v_row from ${locations} x where x.${l("id")} = get_asset_location.location_id;
  if not found or not ${readsLocation("v_row")} then
    ${locationMissing}
  end if;
  return ${locationJson("v_row")} || jsonb_build_object(
    'path', ${pathOf(`v_row.${l("id")}`)},
    'locations', ${nested ? `(select count(*)::integer from ${locations} y where y.${l("parent")} = v_row.${l("id")}${open("y")})` : "0"},
    'assets', ${placesAt ? `(select count(*)::integer from ${assets} y where y.${s("location")} = v_row.${l("id")} and ${isRetired(ctx, "y", true)})` : "0"});
end;
$$;
${userGrant(`${fn("get_asset_location")}(uuid)`)}

-- The locations directly under parent_id, or the top ones when it is null.
create or replace function ${fn("list_asset_locations")}(tenant ${idType}, parent_id uuid default null, include_archived boolean default false, page_size integer default 200)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(z.item order by z.name, z.id), '[]'::jsonb)
  from (
    select ${locationJson("x")} as item, x.${l("name")} as name, x.${l("id")} as id
    from ${locations} x
    where x.${l("tenant")} = list_asset_locations.tenant
      ${nested ? `and x.${l("parent")} is not distinct from list_asset_locations.parent_id` : "and list_asset_locations.parent_id is null"}${
        archives
          ? `
      and (coalesce(list_asset_locations.include_archived, false) or x.${l("archivedAt")} is null)`
          : ""
      }
      and ${readsLocation("x")}
    order by x.${l("name")}, x.${l("id")}
    limit ${pageSize("list_asset_locations.page_size", 200, 1000)}
  ) z
$$;
${userGrant(`${fn("list_asset_locations")}(${idType}, uuid, boolean, integer)`)}
`;

  return `${located ? locationSql : ""}
-- Registers an asset, at location_id when given.
create or replace function ${fn("create_asset")}(tenant ${idType}, kind text, name text, location_id uuid default null, tag text default null, serial_number text default null, latitude double precision default null, longitude double precision default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
begin
  if not ${allowed("create_asset.tenant", manage)} then
    ${forbidden("not allowed to manage assets")}
  end if;
  ${checkLocation("create_asset.tenant", "create_asset.location_id")}${refuse("assets", "location", "create_asset.location_id", "location")}${refuse("assets", "kind", "create_asset.kind", "kind")}${refuse("assets", "tag", "create_asset.tag", "tag")}${refuse("assets", "serial", "create_asset.serial_number", "serial number")}${refuse("assets", "latitude", "coalesce(create_asset.latitude, create_asset.longitude)", "coordinates")}${refuse("assets", "metadata", "create_asset.metadata", "metadata")}${
    ctx.has("assets", "tag")
      ? `
  if create_asset.tag is not null and exists (
    select 1 from ${assets} x where x.${s("tenant")} = create_asset.tenant and x.${s("tag")} = create_asset.tag
  ) then
    ${fail("ASSETS_TAG_TAKEN", "an asset with this tag already exists", "23505")}
  end if;`
      : ""
  }
  insert into ${assets} (${s("tenant")}${also("assets", "location")}${also("assets", "kind")}, ${s("name")}${also("assets", "tag")}${also("assets", "serial")}${also("assets", "latitude")}${also("assets", "longitude")}${also("assets", "metadata")}${also("assets", "createdBy")})
  values (${lines(
    [
      "create_asset.tenant",
      value("assets", "location", "create_asset.location_id"),
      value("assets", "kind", "create_asset.kind"),
      "trim(create_asset.name)",
      value("assets", "tag", "create_asset.tag"),
    ],
    [
      value("assets", "serial", "create_asset.serial_number"),
      value("assets", "latitude", "create_asset.latitude"),
      value("assets", "longitude", "create_asset.longitude"),
      value(
        "assets",
        "metadata",
        "coalesce(create_asset.metadata, '{}'::jsonb)",
      ),
      value("assets", "createdBy", "auth.uid()"),
    ],
  )})
  returning * into v_row;
  ${assetRecord("asset.created", "v_row", "created asset")}
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("create_asset")}(${assetArgs})`)}

-- Changes the keys patch names: kind, name, locationId, tag, serialNumber,
-- status, latitude, longitude and metadata, and the book value keys
-- acquisitionCost, currency, acquiredOn, usefulLifeMonths, residualValue,
-- depreciationMethod and depreciationRateBps. Retiring an asset releases it.
create or replace function ${fn("update_asset")}(asset_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
  v_location uuid;
  v_status text;
begin
  select * into v_row from ${assets} x where x.${s("id")} = update_asset.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, manage)}${
    ownerUpdates
      ? ` and not (${ownsAsset(ctx, "v_row")} and jsonb_typeof(update_asset.patch) = 'object' and not exists (
    select 1 from jsonb_object_keys(update_asset.patch) k where k not in ('name', 'metadata')
  ))`
      : ""
  } then
    ${forbidden("not allowed to manage assets")}
  end if;
  if jsonb_typeof(update_asset.patch) is distinct from 'object' then
    ${invalid("ASSETS_PATCH_INVALID", "patch must be an object")}
  end if;
  ${
    ctx.has("assets", "location")
      ? `v_location := case when update_asset.patch ? 'locationId' then (update_asset.patch ->> 'locationId')::uuid else v_row.${s("location")} end;${
          placesAt
            ? `
  if v_location is distinct from v_row.${s("location")} then
    ${checkLocation(`v_row.${s("tenant")}`, "v_location")}
  end if;`
            : ""
        }`
      : `if nullif(update_asset.patch -> 'locationId', 'null'::jsonb) is not null then
    ${fail("ASSETS_LOCATION_UNSUPPORTED", "this assets table has no location column", "22023")}
  end if;`
  }
  v_status := case when update_asset.patch ? 'status' then update_asset.patch ->> 'status' else ${status("v_row")} end;${refusePatch("assets", "kind", "update_asset.patch", "kind", "kind")}${refusePatch("assets", "tag", "update_asset.patch", "tag", "tag")}${refusePatch("assets", "serial", "update_asset.patch", "serialNumber", "serial number")}${refuse("assets", "latitude", "coalesce(nullif(update_asset.patch -> 'latitude', 'null'::jsonb), nullif(update_asset.patch -> 'longitude', 'null'::jsonb))", "coordinates")}${refusePatch("assets", "metadata", "update_asset.patch", "metadata", "metadata")}${
    ctx.has("assets", "tag")
      ? `
  if update_asset.patch ? 'tag' and update_asset.patch ->> 'tag' is not null and exists (
    select 1 from ${assets} x where x.${s("tenant")} = v_row.${s("tenant")} and x.${s("tag")} = update_asset.patch ->> 'tag' and x.${s("id")} <> v_row.${s("id")}
  ) then
    ${fail("ASSETS_TAG_TAKEN", "an asset with this tag already exists", "23505")}
  end if;`
      : ""
  }
  if v_status = 'retired' and ${isRetired(ctx, "v_row", true)} then
    ${releaseOpen(`v_row.${s("id")}`)}
  end if;${bookValue.before}
  update ${assets} x set${patchSet("assets", "kind", "update_asset.patch", "kind", "update_asset.patch ->> 'kind'")}
    ${s("name")} = case when update_asset.patch ? 'name' then trim(update_asset.patch ->> 'name') else x.${s("name")} end,${
      ctx.has("assets", "location")
        ? `
    ${s("location")} = v_location,`
        : ""
    }${patchSet("assets", "tag", "update_asset.patch", "tag", "update_asset.patch ->> 'tag'")}${patchSet("assets", "serial", "update_asset.patch", "serialNumber", "update_asset.patch ->> 'serialNumber'")}
    ${s("status")} = ${ctx.cast("assets", "status", "v_status")},${patchSet("assets", "latitude", "update_asset.patch", "latitude", "(update_asset.patch ->> 'latitude')::double precision")}${patchSet("assets", "longitude", "update_asset.patch", "longitude", "(update_asset.patch ->> 'longitude')::double precision")}${patchSet("assets", "metadata", "update_asset.patch", "metadata", "coalesce(nullif(update_asset.patch -> 'metadata', 'null'::jsonb), '{}'::jsonb)")}${bookValue.set}${
      holdsPair(ctx)
        ? `
    ${s("assigneeType")} = case when v_status = 'retired' then null else x.${s("assigneeType")} end,
    ${s("assigneeId")} = case when v_status = 'retired' then null else x.${s("assigneeId")} end,`
        : ""
    }${ctx.has("assets", "retiredAt") ? `\n    ${s("retiredAt")} = case when v_status = 'retired' then coalesce(x.${s("retiredAt")}, now()) else null end,` : ""}
    ${s("updatedAt")} = now()
  where x.${s("id")} = v_row.${s("id")}
  returning * into v_row;${bookValue.after}
  ${assetRecord("asset.updated", "v_row", "updated asset")}
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("update_asset")}(uuid, jsonb)`)}

-- Assigns an asset to a member (assignee_type member, a user id) or to a
-- record such as a party. The previous assignment ends. A loan records when
-- the asset is due back (expected_return_on) and its condition on the way out.
create or replace function ${fn("assign_asset")}(asset_id uuid, assignee_type text, assignee_id text, note text default null, expected_return_on date default null, condition_out text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
begin
  select * into v_row from ${assets} x where x.${s("id")} = assign_asset.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, assign)} then
    ${forbidden("not allowed to assign assets")}
  end if;
  if ${isRetired(ctx, "v_row")} then
    ${fail("ASSETS_RETIRED", "a retired asset can't be assigned", "55000")}
  end if;
  if coalesce(assign_asset.assignee_type, '') !~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(assign_asset.assignee_id, '') = '' then
    ${invalid("ASSETS_ASSIGNEE_INVALID", "an assignee needs a lowercase type and an id")}
  end if;
  if assign_asset.assignee_type = 'member' and (
    assign_asset.assignee_id !~ '^[0-9a-fA-F-]{36}$'
    or not ${ctx.scope.canUser("assign_asset.assignee_id::uuid", `v_row.${s("tenant")}`, read)}
  ) then
    ${invalid("ASSETS_ASSIGNEE_INVALID", "the member can't see this organization's assets")}
  end if;${refuse("assignments", "note", "nullif(trim(assign_asset.note), '')", "note")}${refuse("assignments", "expectedReturnOn", "assign_asset.expected_return_on", "return date")}${refuse("assignments", "conditionOut", "nullif(trim(assign_asset.condition_out), '')", "condition")}
  ${ctx.hook("before_asset_assign", [
    ["uuid", `v_row.${s("id")}`],
    ["text", "assign_asset.assignee_type"],
    ["text", "assign_asset.assignee_id"],
  ])}
  ${releaseOpen(`v_row.${s("id")}`)}
  insert into ${assignments} (${g("tenant")}, ${g("asset")}, ${g("assigneeType")}, ${g("assigneeId")}${also("assignments", "note")}${also("assignments", "assignedBy")}${also("assignments", "expectedReturnOn")}${also("assignments", "conditionOut")})
  values (${[
    `v_row.${s("tenant")}`,
    `v_row.${s("id")}`,
    "assign_asset.assignee_type",
    "assign_asset.assignee_id",
    value("assignments", "note", "nullif(trim(assign_asset.note), '')"),
    value("assignments", "assignedBy", "auth.uid()"),
    value("assignments", "expectedReturnOn", "assign_asset.expected_return_on"),
    value(
      "assignments",
      "conditionOut",
      "nullif(trim(assign_asset.condition_out), '')",
    ),
  ]
    .filter((item) => item !== undefined)
    .join(", ")});
  update ${assets} x set ${setHolder(ctx, "assign_asset.assignee_type", "assign_asset.assignee_id", ", ").slice(2)}${holdsPair(ctx) ? ", " : ""}${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${assetRecord("asset.assigned", "v_row", "assigned asset")}
  ${ctx.hook("after_asset_assign", [["uuid", `v_row.${s("id")}`]])}
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("assign_asset")}(uuid, text, text, text, date, text)`)}

-- Ends the asset's current assignment; a no-op when it has none.
-- condition_in records the condition the asset came back in.
create or replace function ${fn("release_asset")}(asset_id uuid, condition_in text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${assets}%rowtype;
begin
  select * into v_row from ${assets} x where x.${s("id")} = release_asset.asset_id for update;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  if not ${allowed(`v_row.${s("tenant")}`, assign)} then
    ${forbidden("not allowed to assign assets")}
  end if;
  if ${holder(ctx, "v_row", "assigneeType")} is not null then${refuse("assignments", "conditionIn", "nullif(trim(release_asset.condition_in), '')", "condition")}${
    present("assignments", "conditionIn")
      ? `
    update ${assignments} y set ${g("conditionIn")} = nullif(trim(release_asset.condition_in), '')
      where y.${g("asset")} = v_row.${s("id")} and y.${g("releasedAt")} is null;`
      : ""
  }
    ${releaseOpen(`v_row.${s("id")}`)}
    update ${assets} x set ${setHolder(ctx, "null", "null", ", ").slice(2)}${holdsPair(ctx) ? ", " : ""}${s("updatedAt")} = now()
      where x.${s("id")} = v_row.${s("id")}
      returning * into v_row;
    ${assetRecord("asset.released", "v_row", "released asset")}
  end if;
  return ${assetJson("v_row")};
end;
$$;
${userGrant(`${fn("release_asset")}(uuid, text)`)}
${acknowledgeSql}
${transferSql}
${parentSql}
${mergeSql}
${ownershipSql}

-- An asset with its location's path and the booking resources and open work
-- items that name it.
create or replace function ${fn("get_asset")}(asset_id uuid)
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
  select * into v_row from ${assets} x where x.${s("id")} = get_asset.asset_id;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  return ${assetJson("v_row")}${bookValueJson(ctx, "v_row")} || jsonb_build_object(
    'locationPath', ${placesAt ? `case when v_row.${s("location")} is null then '[]'::jsonb else ${pathOf(`v_row.${s("location")}`)} end` : "'[]'::jsonb"},
    'links', ${links(`v_row.${s("id")}`)}${
      ctx.has("assets", "parent")
        ? `,
    'parts', coalesce((select jsonb_agg(${assetJson("y")} order by y.${s("name")}, y.${s("id")}) from ${assets} y where y.${s("parent")} = v_row.${s("id")}), '[]'::jsonb)`
        : ""
    });
end;
$$;
${userGrant(`${fn("get_asset")}(uuid)`)}

-- Assets newest first. With location_id, include_sublocations also returns
-- the assets below it. With tenant null an assignee decides the organization.
-- before and before_id (the last row's createdAt and id) page back.
drop function if exists ${fn("list_assets")}(${idType}, uuid, boolean, text, text, text, text, text, timestamptz, integer);
create or replace function ${fn("list_assets")}(tenant ${idType}, location_id uuid default null, include_sublocations boolean default false, kind text default null, status text default null, assignee_type text default null, assignee_id text default null, query text default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  ${
    nested && placesAt
      ? `with recursive below as (
    select y.${l("id")} as id, 0 as depth from ${locations} y where y.${l("id")} = list_assets.location_id
    union all
    select y.${l("id")}, below.depth + 1 from ${locations} y join below on y.${l("parent")} = below.id
    where coalesce(list_assets.include_sublocations, false) and below.depth < 64
  )
  `
      : ""
  }select coalesce(jsonb_agg(z.item order by z.created_at desc, z.id desc), '[]'::jsonb)
  from (
    select ${assetJson("x")} as item, x.${s("createdAt")} as created_at, x.${s("id")} as id
    from ${assets} x
    where (list_assets.tenant is null or x.${s("tenant")} = list_assets.tenant)
      and (list_assets.location_id is null or ${ctx.has("assets", "location") ? `x.${s("location")} ${nested && placesAt ? "in (select below.id from below)" : "= list_assets.location_id"}` : "false"})
      and (list_assets.kind is null or ${kinded ? `x.${s("kind")} = list_assets.kind` : "false"})
      and (list_assets.status is null or ${status("x")} = list_assets.status)
      and (list_assets.assignee_type is null or ${holder(ctx, "x", "assigneeType")} = list_assets.assignee_type)
      and (list_assets.assignee_id is null or ${holder(ctx, "x", "assigneeId")} = list_assets.assignee_id)
      and (list_assets.query is null or x.${s("name")} ilike '%' || list_assets.query || '%'${ctx.has("assets", "tag") ? ` or x.${s("tag")} = list_assets.query` : ""}${ctx.has("assets", "serial") ? ` or x.${s("serial")} = list_assets.query` : ""})
      and ${keysetBefore(`x.${s("createdAt")}`, `x.${s("id")}`, "list_assets.before", "list_assets.before_id")}
      and ${readsAsset("x")}
    order by x.${s("createdAt")} desc, x.${s("id")} desc
    limit ${pageSize("list_assets.page_size", 50, 500)}
  ) z
$$;
${userGrant(`${fn("list_assets")}(${listArgs})`)}

-- The assets of an organization as a keyset page (ADR 0749, 0949), newest first.
-- filters is { kind, status, assigneeType, assigneeId, locationId (each a value
-- or a list of them), includeSublocations (with locationId, also the assets
-- below it), search (name, tag and serial number), sort, direction, facet,
-- count, limit, after, paged, total, totalCap }. The caller sees the
-- assets list_assets shows.
create or replace function ${fn("page_assets")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_assets.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(pageList)}
begin
  if jsonb_typeof(v_filters) <> 'object' then
    ${invalid("ASSETS_INVALID", "filters must be an object")}
  end if;
  if ${filterHasInvalid("locationId")} then
    ${invalid("ASSETS_INVALID", "locationId must be a uuid")}
  end if;
  ${listBody(pageList)}
end;
$$;
${userGrant(`${fn("page_assets")}(${idType}, jsonb)`)}

-- An asset's assignments, newest first.
create or replace function ${fn("asset_assignment_history")}(asset_id uuid, page_size integer default 50)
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
  select * into v_row from ${assets} x where x.${s("id")} = asset_assignment_history.asset_id;
  if not found or not ${readsAsset("v_row")} then
    ${assetMissing}
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.assigned_at desc, z.id)
    from (
      select ${assignmentJson("y")} as item, y.${g("assignedAt")} as assigned_at, y.${g("id")} as id
      from ${assignments} y where y.${g("asset")} = v_row.${s("id")}
      order by y.${g("assignedAt")} desc, y.${g("id")}
      limit ${pageSize("asset_assignment_history.page_size", 50, 500)}
    ) z
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("asset_assignment_history")}(uuid, integer)`)}

-- The assets and locations within radius_meters of a point, nearest first,
-- each with distanceMeters. ${postgis ? "PostGIS geography (ST_DWithin)." : "The haversine distance on latitude and longitude."}
create or replace function ${fn("assets_near")}(tenant ${idType}, latitude double precision, longitude double precision, radius_meters double precision, kind text default null, page_size integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  ${postgis ? `v_point extensions.geography := ${geographyPoint("assets_near.latitude", "assets_near.longitude")};` : `v_dlat double precision := assets_near.radius_meters / 111320.0;\n  v_dlng double precision := assets_near.radius_meters / (111320.0 * greatest(cos(radians(assets_near.latitude)), 0.01));`}
  v_limit integer := ${pageSize("assets_near.page_size", 50, 500)};
begin
  if not ${allowed("assets_near.tenant", read)} then
    ${forbidden("not allowed to read assets")}
  end if;
  if assets_near.latitude is null or assets_near.longitude is null or assets_near.latitude not between -90 and 90 or assets_near.longitude not between -180 and 180 then
    ${invalid("ASSETS_POINT_INVALID", "latitude must be between -90 and 90 and longitude between -180 and 180")}
  end if;
  if assets_near.radius_meters is null or assets_near.radius_meters <= 0 or assets_near.radius_meters > 1000000 then
    ${invalid("ASSETS_RADIUS_INVALID", "radius_meters must be above 0 and at most 1000000")}
  end if;
  return jsonb_build_object(
    'assets', ${
      tracked
        ? `coalesce((
      select jsonb_agg(z.item || jsonb_build_object('distanceMeters', z.distance) order by z.distance, z.id)
      from (
        select ${assetJson("x")} as item, ${distance("x", "assets")} as distance, x.${s("id")} as id
        from ${assets} x
        where x.${s("tenant")} = assets_near.tenant and x.${s("latitude")} is not null and ${isRetired(ctx, "x", true)}
          and (assets_near.kind is null or ${kinded ? `x.${s("kind")} = assets_near.kind` : "false"})
          and ${near("x", "assets")}
        order by 2, 3
        limit v_limit
      ) z
    ), '[]'::jsonb)`
        : "'[]'::jsonb"
    },
    'locations', ${
      placed
        ? `coalesce((
      select jsonb_agg(z.item || jsonb_build_object('distanceMeters', z.distance) order by z.distance, z.id)
      from (
        select ${locationJson("x")} as item, ${distance("x", "locations")} as distance, x.${l("id")} as id
        from ${locations} x
        where x.${l("tenant")} = assets_near.tenant and x.${l("latitude")} is not null${open("x")}
          and ${near("x", "locations")}
        order by 2, 3
        limit v_limit
      ) z
    ), '[]'::jsonb)`
        : "'[]'::jsonb"
    });
end;
$$;
${userGrant(`${fn("assets_near")}(${idType}, double precision, double precision, double precision, text, integer)`)}

-- The locations whose area contains a point, smallest area first. Needs the
-- postgis option.
create or replace function ${fn("asset_locations_at")}(tenant ${idType}, latitude double precision, longitude double precision)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${allowed("asset_locations_at.tenant", read)} then
    ${forbidden("not allowed to read assets")}
  end if;
  ${
    postgis && located
      ? `return coalesce((
    select jsonb_agg(z.item order by z.size, z.id)
    from (
      select ${locationJson("x")} as item, extensions.st_area(x.area) as size, x.${l("id")} as id
      from ${locations} x
      where x.${l("tenant")} = asset_locations_at.tenant${open("x")} and x.area is not null
        and extensions.st_covers(x.area, ${geographyPoint("asset_locations_at.latitude", "asset_locations_at.longitude")})
    ) z
  ), '[]'::jsonb);`
      : needsPostgis
  }
end;
$$;
${userGrant(`${fn("asset_locations_at")}(${idType}, double precision, double precision)`)}

-- Names the asset a booking resource, a work item or an order, invoice or
-- quote line is about; a null asset_id clears it. target_type is one of
-- ${targetNames || "the installed link targets"}.
create or replace function ${fn("set_asset_link")}(target_type text, target_id uuid, asset_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${idType};
begin
  ${
    linkTargets.length === 0
      ? invalid(
          "ASSETS_LINK_UNSUPPORTED",
          "install bookings, tasks, orders, invoices or quotes to link assets",
        )
      : `case set_asset_link.target_type
  ${linkTargets.join("\n  ")}
  else
    ${invalid("ASSETS_LINK_UNSUPPORTED", `target_type must be one of ${targetNames}`)}
  end case;
  if v_tenant is null then
    ${targetMissing}
  end if;
  ${recordGuard({ scope: ctx.scope, tenant: "v_tenant", read, write: manage, missing: targetMissing, forbidden: forbidden("not allowed to manage assets"), service: SERVICE_CALLER })}
  if set_asset_link.asset_id is not null and not exists (
    select 1 from ${assets} y where y.${s("id")} = set_asset_link.asset_id and y.${s("tenant")} = v_tenant
  ) then
    ${assetMissing}
  end if;
  ${linkWrites.join("\n  ")}
  return jsonb_build_object('targetType', set_asset_link.target_type, 'targetId', set_asset_link.target_id, 'assetId', set_asset_link.asset_id);`
  }
end;
$$;
${userGrant(`${fn("set_asset_link")}(text, uuid, uuid)`)}
`;
}
