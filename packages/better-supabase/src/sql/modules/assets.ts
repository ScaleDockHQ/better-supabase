import type { AssetsEvents } from "../../blocks/assets/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  accountingContributions,
  accountingSourcesSql,
} from "../accounting-sources-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, triggerGrant, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import {
  assetAccountingSources,
  DEPRECIATION_COLUMNS,
  depreciates,
  depreciationFunctions,
  depreciationTables,
} from "./assets-depreciation.ts";
import { dueCheckImportTargets, dueChecksSql } from "./assets-due-checks.ts";
import {
  assetsFunctions,
  assetsPostgis,
  GEOGRAPHY,
  geographyPoint,
  hasCoordinates,
} from "./assets-functions.ts";
import { assetImportSql, assetImportTargets } from "./assets-import.ts";
import { lineLinks, ownershipCheck } from "./assets-links.ts";
import { meterImportTargets, meterReadingsSql } from "./assets-meters.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const LOCATION_PAYLOAD = [
  "organizationId",
  "id",
  "kind",
  "name",
  "parentId",
] as const;

const ASSET_PAYLOAD = [
  "organizationId",
  "id",
  "kind",
  "name",
  "status",
  "locationId",
  "assigneeType",
  "assigneeId",
] as const;

const EVENTS: BlockSqlEvents<AssetsEvents> = {
  "asset_location.created": {
    subject: "asset-locations",
    payload: LOCATION_PAYLOAD,
  },
  "asset_location.updated": {
    subject: "asset-locations",
    payload: LOCATION_PAYLOAD,
  },
  "asset_location.archived": {
    subject: "asset-locations",
    payload: LOCATION_PAYLOAD,
  },
  "asset_location.restored": {
    subject: "asset-locations",
    payload: LOCATION_PAYLOAD,
  },
  "asset.created": { subject: "assets", payload: ASSET_PAYLOAD },
  "asset.updated": { subject: "assets", payload: ASSET_PAYLOAD },
  "asset.assigned": { subject: "assets", payload: ASSET_PAYLOAD },
  "asset.released": { subject: "assets", payload: ASSET_PAYLOAD },
  "asset.transferred": {
    subject: "assets",
    payload: [
      ...ASSET_PAYLOAD,
      "ownership",
      "previousOwnership",
      "effectiveAt",
    ],
  },
  "asset.merged": {
    subject: "assets",
    payload: [...ASSET_PAYLOAD, "droppedId", "droppedName", "moved"],
  },
  "asset.depreciated": {
    subject: "assets",
    payload: [
      "organizationId",
      "id",
      "assetId",
      "periodStart",
      "amount",
      "currency",
      "entryId",
    ],
  },
  "asset.disposed": {
    subject: "assets",
    payload: [
      "organizationId",
      "id",
      "disposedOn",
      "amount",
      "currency",
      "entryId",
    ],
  },
};

const NAMES: BlockSqlNames = {
  options: ["postgis"],
  entities: {
    asset: {
      table: "assets",
      singular: "asset",
      primary: true,
      subject: {
        title: "name",
        permissions: { read: "read", write: "manage" },
        search: { title: "name", body: [] },
      },
    },
    asset_location: {
      table: "locations",
      singular: "asset_location",
      subject: {
        title: "name",
        permissions: { read: "read", write: "manage" },
      },
    },
  },
  events: EVENTS,
  hooks: ["before_asset_assign", "after_asset_assign"],
  tables: {
    locations: {
      name: "asset_locations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        parent: "parent_id",
        kind: "kind",
        name: "name",
        code: "code",
        address: "address",
        latitude: "latitude",
        longitude: "longitude",
        metadata: "metadata",
        archivedAt: "archived_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: ["code", "address", "latitude", "longitude", "metadata"],
    },
    assets: {
      name: "assets",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        location: "location_id",
        kind: "kind",
        name: "name",
        tag: "tag",
        serial: "serial_number",
        make: "make",
        model: "model",
        modelYear: "model_year",
        ownership: "ownership",
        product: "product_id",
        parent: "parent_id",
        status: "status",
        assigneeType: "assignee_type",
        assigneeId: "assignee_id",
        latitude: "latitude",
        longitude: "longitude",
        metadata: "metadata",
        retiredAt: "retired_at",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
        ...DEPRECIATION_COLUMNS,
      },
      optional: [
        "tag",
        "serial",
        "make",
        "model",
        "modelYear",
        "ownership",
        "product",
        "parent",
        "latitude",
        "longitude",
        "metadata",
        "retiredAt",
        "createdBy",
        ...Object.keys(DEPRECIATION_COLUMNS),
      ],
      typed: ["status"],
    },
    assignments: {
      name: "asset_assignments",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        assigneeType: "assignee_type",
        assigneeId: "assignee_id",
        note: "note",
        ownership: "ownership",
        assignedBy: "assigned_by",
        assignedAt: "assigned_at",
        releasedAt: "released_at",
      },
      optional: ["note", "ownership", "assignedBy"],
    },
    meterReadings: {
      name: "asset_meter_readings",
      app: {},
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        unit: "unit",
        value: "value",
        readAt: "read_at",
        reason: "reason",
        createdAt: "created_at",
      },
    },
    dueChecks: {
      name: "asset_due_checks",
      app: {},
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        checkType: "check_type",
        intervalDays: "interval_days",
        lastDoneAt: "last_done_at",
        nextDueAt: "next_due_at",
        result: "result",
        updatedAt: "updated_at",
      },
    },
    identifiers: {
      name: "asset_identifiers",
      app: {},
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        type: "type",
        value: "value",
        updatedAt: "updated_at",
      },
    },
    depreciations: {
      name: "asset_depreciations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        periodStart: "period_start",
        amount: "amount",
        entry: "entry_id",
        createdAt: "created_at",
      },
    },
  },
};

/** A latitude and longitude pair, both set or both null. */
const coordinates = (latitude: string, longitude: string): string =>
  `${latitude} double precision check (${latitude} between -90 and 90),
  ${longitude} double precision check (${longitude} between -180 and 180),`;

const pointColumn = (latitude: string, longitude: string): string =>
  `point ${GEOGRAPHY}(Point, 4326) generated always as (case when ${latitude} is null then null else ${geographyPoint(latitude, longitude)} end) stored,`;

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const locations = ctx.table("locations");
  const assets = ctx.table("assets");
  const assignments = ctx.table("assignments");
  const l = (column: string): string => ctx.col("locations", column);
  const s = (column: string): string => ctx.col("assets", column);
  const g = (column: string): string => ctx.col("assignments", column);
  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("assets");
  const read = ctx.permission("read", permissions.read);
  const postgis = assetsPostgis(ctx);
  const idType = ctx.idType;

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const policyName = (logical: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_read`);

  // A column definition, left out when the app maps the column to null.
  const column = (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has(table, logical)
      ? `\n  ${definition(ctx.col(table, logical))},`
      : "";

  const object = (table: string, logical: string): string =>
    column(
      table,
      logical,
      (name) =>
        `${name} jsonb not null default '{}'::jsonb check (jsonb_typeof(${name}) = 'object')`,
    );

  // The constraints that close a table, after its last column.
  const constraints = (checks: readonly (string | undefined)[]): string =>
    checks
      .filter((check) => check !== undefined)
      .map((check) => `,\n  ${check}`)
      .join("");

  const placed = hasCoordinates(ctx, "locations");
  const tracked = hasCoordinates(ctx, "assets");

  const links = [
    ctx.installed("bookings") && ctx.of("bookings").manages
      ? `alter table ${ctx.of("bookings").table("resources")} add column if not exists asset_id uuid references ${assets} (${s("id")}) on delete set null;
create index if not exists ${sqlIdent(`${ctx.of("bookings").tableName("resources").name}_asset_idx`)} on ${ctx.of("bookings").table("resources")} (asset_id) where asset_id is not null;`
      : "",
    ctx.installed("tasks") && ctx.of("tasks").manages
      ? `alter table ${ctx.of("tasks").table("items")} add column if not exists asset_id uuid references ${assets} (${s("id")}) on delete set null;
create index if not exists ${sqlIdent(`${ctx.of("tasks").tableName("items").name}_asset_idx`)} on ${ctx.of("tasks").table("items")} (asset_id) where asset_id is not null;`
      : "",
    ...lineLinks(ctx).map(
      (
        line,
      ) => `alter table ${line.table} add column if not exists asset_id uuid references ${assets} (${s("id")}) on delete set null;
create index if not exists ${sqlIdent(`${line.name}_asset_idx`)} on ${line.table} (asset_id) where asset_id is not null;`,
    ),
  ]
    .filter((part) => part !== "")
    .join("\n");

  const tables = ctx.manages
    ? `${postgis ? "create extension if not exists postgis with schema extensions;\n" : ""}create table if not exists ${locations} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${idType} not null,
  ${l("parent")} uuid references ${locations} (${l("id")}) on delete restrict,
  -- site, building, floor, unit, room, or the app's own kind.
  ${l("kind")} text not null check (${l("kind")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${l("name")} text not null check (length(${l("name")}) between 1 and 200),${column("locations", "code", (code) => `${code} text check (${code} is null or length(${code}) between 1 and 100)`)}${object("locations", "address")}${placed ? `\n  ${coordinates(l("latitude"), l("longitude"))}` : ""}${postgis ? `${placed ? `\n  ${pointColumn(l("latitude"), l("longitude"))}` : ""}\n  -- A site's or unit's outline, from GeoJSON.\n  area ${GEOGRAPHY}(MultiPolygon, 4326),` : ""}${object("locations", "metadata")}
  ${l("archivedAt")} timestamptz,
  ${l("createdAt")} timestamptz not null default now(),
  ${l("updatedAt")} timestamptz not null default now()${constraints([
    ctx.has("locations", "code")
      ? `unique (${l("tenant")}, ${l("code")})`
      : undefined,
    placed
      ? `check ((${l("latitude")} is null) = (${l("longitude")} is null))`
      : undefined,
  ])}
);
create index if not exists ${name("locations", "parent_idx")} on ${locations} (${l("parent")}, ${l("tenant")});${placed ? `\ncreate index if not exists ${name("locations", "coordinates_idx")} on ${locations} (${l("tenant")}, ${l("latitude")}, ${l("longitude")}) where ${l("latitude")} is not null;` : ""}
${postgis ? `${placed ? `create index if not exists ${name("locations", "point_idx")} on ${locations} using gist (point);\n` : ""}create index if not exists ${name("locations", "area_idx")} on ${locations} using gist (area);\n` : ""}
create table if not exists ${assets} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${idType} not null,
  ${s("location")} uuid references ${locations} (${l("id")}) on delete set null,
  ${s("kind")} text not null check (${s("kind")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${s("name")} text not null check (length(${s("name")}) between 1 and 200),${ctx.has("assets", "tag") ? "\n  -- The asset tag, unique per organization." : ""}${column("assets", "tag", (tag) => `${tag} text check (${tag} is null or length(${tag}) between 1 and 100)`)}${column("assets", "serial", (serial) => `${serial} text check (${serial} is null or length(${serial}) <= 200)`)}${column("assets", "make", (make) => `${make} text`)}${column("assets", "model", (model) => `${model} text`)}${column("assets", "modelYear", (year) => `${year} integer`)}${column("assets", "ownership", (ownership) => `${ownership} text ${ownershipCheck(ownership)}`)}${column("assets", "product", (product) => `${product} uuid`)}${ctx.has("assets", "parent") ? "\n  -- The asset this one is part of or fitted to, such as a tractor's loader." : ""}${column("assets", "parent", (parent) => `${parent} uuid references ${assets} (${s("id")}) on delete set null`)}
  ${s("status")} text not null default 'active' check (${s("status")} in ('active', 'maintenance', 'retired')),
  -- member (a user id) or a subject type such as party, with its id.
  ${s("assigneeType")} text check (${s("assigneeType")} is null or ${s("assigneeType")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${s("assigneeId")} text,${tracked ? `\n  -- Where a moving asset (a vehicle) was last seen.\n  ${coordinates(s("latitude"), s("longitude"))}` : ""}${postgis && tracked ? `\n  ${pointColumn(s("latitude"), s("longitude"))}` : ""}${object("assets", "metadata")}${column("assets", "retiredAt", (retired) => `${retired} timestamptz`)}${column("assets", "createdBy", (createdBy) => `${createdBy} uuid`)}
  ${s("createdAt")} timestamptz not null default now(),
  ${s("updatedAt")} timestamptz not null default now()${constraints([
    ctx.has("assets", "tag")
      ? `unique (${s("tenant")}, ${s("tag")})`
      : undefined,
    `check ((${s("assigneeType")} is null) = (${s("assigneeId")} is null))`,
    tracked
      ? `check ((${s("latitude")} is null) = (${s("longitude")} is null))`
      : undefined,
  ])}
);
create index if not exists ${name("assets", "location_idx")} on ${assets} (${s("location")}, ${s("tenant")});
create index if not exists ${name("assets", "assignee_idx")} on ${assets} (${s("tenant")}, ${s("assigneeType")}, ${s("assigneeId")}) where ${s("assigneeType")} is not null;
create index if not exists ${name("assets", "kind_idx")} on ${assets} (${s("tenant")}, ${s("kind")}, ${s("status")});
create index if not exists ${name("assets", "created_idx")} on ${assets} (${s("tenant")}, ${s("createdAt")} desc, ${s("id")} desc);${ctx.has("assets", "parent") ? `\ncreate index if not exists ${name("assets", "parent_idx")} on ${assets} (${s("parent")}) where ${s("parent")} is not null;` : ""}${tracked ? `\ncreate index if not exists ${name("assets", "coordinates_idx")} on ${assets} (${s("tenant")}, ${s("latitude")}, ${s("longitude")}) where ${s("latitude")} is not null;` : ""}
${postgis && tracked ? `create index if not exists ${name("assets", "point_idx")} on ${assets} using gist (point);\n` : ""}
create table if not exists ${assignments} (
  ${g("id")} uuid primary key default gen_random_uuid(),
  ${g("tenant")} ${idType} not null,
  ${g("asset")} uuid not null references ${assets} (${s("id")}) on delete cascade,
  ${g("assigneeType")} text not null,
  ${g("assigneeId")} text not null,${column("assignments", "note", (note) => `${note} text check (${note} is null or length(${note}) <= 2000)`)}${column("assignments", "ownership", (ownership) => `${ownership} text ${ownershipCheck(ownership)}`)}${column("assignments", "assignedBy", (by) => `${by} uuid`)}
  ${g("assignedAt")} timestamptz not null default now(),
  ${g("releasedAt")} timestamptz
);
create unique index if not exists ${name("assignments", "open_idx")} on ${assignments} (${g("asset")}) where ${g("releasedAt")} is null;
create index if not exists ${name("assignments", "history_idx")} on ${assignments} (${g("asset")}, ${g("assignedAt")} desc);

${lockModuleTable(ctx, "locations", { read: true })}
${renderPolicy(makePolicy({ table: locations, name: policyName("locations"), command: "select", roles: ["authenticated"], using: ctx.scope.check(l("tenant"), read) }), { target: locations })}
${lockModuleTable(ctx, "assets", { read: true })}
${renderPolicy(
  makePolicy({
    table: assets,
    name: policyName("assets"),
    command: "select",
    roles: ["authenticated"],
    using: `${ctx.scope.check(s("tenant"), read)}
    or (${s("assigneeType")} = 'member' and ${s("assigneeId")} = (select auth.uid())::text)`,
  }),
  { target: assets },
)}
${lockModuleTable(ctx, "assignments", { read: true })}
${renderPolicy(makePolicy({ table: assignments, name: policyName("assignments"), command: "select", roles: ["authenticated"], using: `${g("asset")} in (select y.${s("id")} from ${assets} y)` }), { target: assignments })}

-- A location's parent is in the same organization and never one of its own
-- descendants, so the hierarchy stays a tree.
create or replace function ${fn("asset_location_check_parent")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.${l("parent")} is null then
    return new;
  end if;
  if not exists (
    select 1 from ${locations} x where x.${l("id")} = new.${l("parent")} and x.${l("tenant")} = new.${l("tenant")}
  ) then
    ${fail("ASSETS_LOCATION_NOT_FOUND", "the parent location doesn't exist in this organization", "P0002")}
  end if;
  if tg_op = 'UPDATE' and exists (
    with recursive up as (
      select x.${l("id")} as id, x.${l("parent")} as parent, 1 as depth from ${locations} x where x.${l("id")} = new.${l("parent")}
      union all
      select x.${l("id")}, x.${l("parent")}, up.depth + 1 from ${locations} x join up on x.${l("id")} = up.parent where up.depth < 64
    )
    select 1 from up where up.id = new.${l("id")}
  ) then
    ${fail("ASSETS_LOCATION_CYCLE", "a location can't be inside one of its own sublocations", "23514")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("asset_location_check_parent")}()`)}
drop trigger if exists ${ctx.trigger("asset_locations_parent")} on ${locations};
create trigger ${ctx.trigger("asset_locations_parent")} before insert or update of ${l("parent")} on ${locations}
  for each row execute function ${fn("asset_location_check_parent")}();
${ctx.has("assets", "parent") ? assetParentCheck(ctx) : ""}
${depreciationTables(ctx)}
${links}
`
    : "";

  return `${schemaPreamble(ctx)}
${tables}
${assetsFunctions(ctx)}
${meterReadingsSql(ctx)}
${dueChecksSql(ctx)}
${depreciationFunctions(ctx)}
${assetImportSql(ctx)}
${accountingSourcesSql(ctx, assetAccountingSources(ctx))}
${assetsSubjectMerge(ctx)}`;
}

// A parent asset is in the same organization and never one of the asset's own
// parts, so the parts stay a tree.
function assetParentCheck(ctx: BlockSqlContext): string {
  const assets = ctx.table("assets");
  const s = (column: string): string => ctx.col("assets", column);
  const fn = ctx.fn("asset_check_parent");

  return `create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.${s("parent")} is null then
    return new;
  end if;
  if not exists (
    select 1 from ${assets} x where x.${s("id")} = new.${s("parent")} and x.${s("tenant")} = new.${s("tenant")}
  ) then
    ${fail("ASSETS_PARENT_NOT_FOUND", "the parent asset doesn't exist in this organization", "P0002")}
  end if;
  if new.${s("parent")} = new.${s("id")} or (tg_op = 'UPDATE' and exists (
    with recursive up as (
      select x.${s("id")} as id, x.${s("parent")} as parent, 1 as depth from ${assets} x where x.${s("id")} = new.${s("parent")}
      union all
      select x.${s("id")}, x.${s("parent")}, up.depth + 1 from ${assets} x join up on x.${s("id")} = up.parent where up.depth < 64
    )
    select 1 from up where up.id = new.${s("id")}
  )) then
    ${fail("ASSETS_PARENT_CYCLE", "an asset can't be part of one of its own parts", "23514")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${ctx.trigger("assets_parent")} on ${assets};
create trigger ${ctx.trigger("assets_parent")} before insert or update of ${s("parent")} on ${assets}
  for each row execute function ${fn}();`;
}

// Moves the assets a merged record holds, and their assignment history, to
// the record that is kept.
function assetsSubjectMerge(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const subjects = registeredSubjects(ctx.subjects, ctx.naming).map(
    (subject) =>
      [
        subject.type,
        { table: `${subject.schema}.${subject.table}`, extra: {} },
      ] as const,
  );

  return subjectMergeHandler(
    ctx,
    subjects,
    `${moveSubjectRows(
      {
        table: ctx.table("assets"),
        type: ctx.col("assets", "assigneeType"),
        id: ctx.col("assets", "assigneeId"),
      },
      "v_type",
    )}
    ${moveSubjectRows(
      {
        table: ctx.table("assignments"),
        type: ctx.col("assignments", "assigneeType"),
        id: ctx.col("assignments", "assigneeId"),
      },
      "v_type",
    )}`,
  );
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const id = "{id}";

  return [
    {
      name: "list_assets",
      args: [
        id,
        "uuid",
        "boolean",
        "text",
        "text",
        "text",
        "text",
        "text",
        "timestamptz",
        "uuid",
        "integer",
      ],
      returns: "jsonb",
    },
    { name: "page_assets", args: [id, "jsonb"], returns: "jsonb" },
    { name: "get_asset", args: ["uuid"], returns: "jsonb" },
    {
      name: "assign_asset",
      args: ["uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    ...(ctx.has("assets", "ownership")
      ? [
          {
            name: "transfer_asset",
            args: ["uuid", "text", "text", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
        ]
      : []),
    { name: "merge_assets", args: ["uuid", "uuid"], returns: "jsonb" },
    ...(ctx.has("assets", "parent")
      ? [{ name: "set_asset_parent", args: ["uuid", "uuid"], returns: "jsonb" }]
      : []),
    ...(depreciates(ctx)
      ? [
          {
            name: "dispose_asset",
            args: ["uuid", "date", "bigint", "text"],
            returns: "jsonb",
          },
          {
            name: "list_asset_depreciations",
            args: ["uuid", "integer"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}

export const ASSETS: BlockSqlDefinition = {
  internal: ["asset_location_check_parent", "asset_check_parent"],
  name: "assets",
  scopes: ["tenant"],
  title: "Assets and locations",
  description:
    "A location hierarchy (site, building, unit) and an asset registry with tags, status, coordinates and assignment to members or records. Optional PostGIS stores points and areas as geography; bookings resources and work items can name an asset.",
  requires: ["memberships", "permissions"],
  integrates: [
    "accounting",
    "bookings",
    "tasks",
    "orders",
    "invoices",
    "quotes",
    "outbox",
    "audit",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contract,
  build,
  contributes: {
    accounting: (own) =>
      accountingContributions(own, assetAccountingSources(own)),
    imports: (own) => [
      ...meterImportTargets(own),
      ...dueCheckImportTargets(own),
      ...assetImportTargets(own),
    ],
  },
};
