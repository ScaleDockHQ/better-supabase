import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { lifecycleGrant } from "../shared.ts";
import { columns } from "./inventory-stock.ts";
import { QUANTITY as LEVEL_QUANTITY } from "./inventory-tracking.ts";

const QUANTITY = "numeric(18, 6)";
const SQL_FUNCTION = /^([a-z_][a-z0-9_]*)\.([a-z_][a-z0-9_]*)$/u;

/** What `options.serialAssets` resolves to (B2). */
export interface SerialAssets {
  /** The app's asset function, quoted, or null to use `create_asset`. */
  readonly upsertAsset: string | null;
}

/**
 * Reads `options.serialAssets`: `true`, or `{ upsertAsset: "schema.name" }`
 * naming the app function `receive_asset_unit` calls for the asset. Null when
 * off.
 */
export function serialAssetsOf(ctx: BlockSqlContext): SerialAssets | null {
  const raw: unknown = ctx.option("serialAssets");
  const at = "blocks.inventory.options.serialAssets";

  if (typeof raw !== "object" || raw === null) {
    return ctx.flag("serialAssets", false) ? { upsertAsset: null } : null;
  }

  const entries: [string, unknown][] = Object.entries(raw);
  const extra = entries.find(([key]) => key !== "upsertAsset");

  if (extra !== undefined) {
    throw new TypeError(`${at} has no key "${extra[0]}"`);
  }

  const name = entries.find(([key]) => key === "upsertAsset")?.[1];

  if (name === undefined) {
    return { upsertAsset: null };
  }

  const match = typeof name === "string" ? SQL_FUNCTION.exec(name) : null;

  if (match === null) {
    throw new TypeError(
      `${at}.upsertAsset must be a schema-qualified function name, such as "public.upsert_unit_asset"`,
    );
  }

  return { upsertAsset: `"${match[1]!}"."${match[2]!}"` };
}

const tenantExport = { tenant: "tenant", export: true } as const;

export function reorderColumns(ctx: BlockSqlContext): string {
  const lv = columns(ctx, "levels");

  const max = ctx.has("levels", "maxLevel")
    ? `\n  ${lv("maxLevel")} ${LEVEL_QUANTITY} constraint bsb_stock_levels_max_level check (${lv("maxLevel")} > 0),`
    : "";

  return ctx.has("levels", "reorderSupplierType") &&
    ctx.has("levels", "reorderSupplierId")
    ? `${max}
  ${lv("reorderSupplierType")} text,
  ${lv("reorderSupplierId")} text,
  constraint bsb_stock_levels_reorder_supplier check ((${lv("reorderSupplierType")} is null) = (${lv("reorderSupplierId")} is null)),`
    : max;
}

/** Extension table declarations for B1, B4, B8 and B24. */
export const EXTENSION_TABLES: Readonly<Record<string, BlockSqlTableSpec>> = {
  stockRequests: {
    name: "stock_requests",
    app: { writes: false },
    lifecycle: tenantExport,
    columns: {
      tenant: "tenant_id",
      key: "request_key",
      fn: "fn_name",
      fingerprint: "fingerprint",
      result: "result",
      createdAt: "created_at",
    },
  },
  purchaseOrderLineOrigins: {
    name: "purchase_order_line_origins",
    app: {},
    lifecycle: tenantExport,
    optionalTable: true,
    columns: {
      id: "id",
      tenant: "tenant_id",
      line: "line_id",
      documentType: "document_type",
      documentId: "document_id",
      lineRef: "line_ref",
      quantity: "quantity",
      received: "received",
      createdAt: "created_at",
    },
  },
  supplierReturns: {
    name: "supplier_returns",
    app: {},
    lifecycle: tenantExport,
    optionalTable: true,
    columns: {
      id: "id",
      tenant: "tenant_id",
      purchaseOrder: "purchase_order_id",
      purchaseOrderLine: "purchase_order_line_id",
      movement: "movement_id",
      quantity: "quantity",
      bin: "bin_id",
      reason: "reason",
      creditInvoice: "credit_invoice_id",
      createdAt: "created_at",
    },
  },
  countRounds: {
    name: "stock_count_rounds",
    app: {},
    lifecycle: tenantExport,
    optionalTable: true,
    columns: {
      id: "id",
      tenant: "tenant_id",
      count: "count_id",
      roundNumber: "round_number",
      snapshot: "snapshot",
      startedAt: "started_at",
    },
  },
};

/** Tables and indexes added by B1, B2, B4, B8, B23 and B24. */
export function inventoryExtensionTables(ctx: BlockSqlContext): string {
  const requests = ctx.table("stockRequests");
  const tc = ctx.colName("levels", "tenant");
  const origins = ctx.table("purchaseOrderLineOrigins");
  const returns = ctx.table("supplierReturns");
  const rounds = ctx.table("countRounds");

  const oneAllocIndex =
    ctx.flag("oneAllocationPerLine", false) && ctx.hasTable("allocations")
      ? (() => {
          const al = columns(ctx, "allocations");

          return `
create unique index if not exists bsb_stock_allocations_one_open_per_line_idx
  on ${ctx.table("allocations")} (${al("tenant")}, ${al("documentType")}, ${al("documentId")}, ${al("line")})
  where ${al("status")} = 'open' and ${al("line")} is not null;`;
        })()
      : "";

  const serialAssetIndex =
    serialAssetsOf(ctx) !== null &&
    ctx.hasTable("serials") &&
    ctx.has("serials", "asset")
      ? (() => {
          const sr = columns(ctx, "serials");

          return `
create unique index if not exists bsb_stock_serials_one_per_asset_idx
  on ${ctx.table("serials")} (${sr("asset")})
  where ${sr("asset")} is not null;`;
        })()
      : "";

  const homeBinColumn =
    ctx.hasTable("levels") && ctx.has("levels", "homeBin")
      ? `\nalter table ${ctx.table("levels")} add column if not exists ${columns(ctx, "levels")("homeBin")} uuid;`
      : "";

  const serialExtraColumns = ctx.hasTable("serials")
    ? [
        ctx.has("serials", "asset")
          ? `\nalter table ${ctx.table("serials")} add column if not exists ${columns(ctx, "serials")("asset")} uuid;`
          : "",
        ctx.has("serials", "unitCost")
          ? `\nalter table ${ctx.table("serials")} add column if not exists ${columns(ctx, "serials")("unitCost")} bigint;`
          : "",
      ].join("")
    : "";

  const allocationExtraColumns = ctx.hasTable("allocations")
    ? [
        ctx.has("allocations", "dueAt")
          ? `\nalter table ${ctx.table("allocations")} add column if not exists ${columns(ctx, "allocations")("dueAt")} timestamptz;`
          : "",
        ctx.has("allocations", "serials")
          ? `\nalter table ${ctx.table("allocations")} add column if not exists ${columns(ctx, "allocations")("serials")} text[];`
          : "",
      ].join("")
    : "";

  const poLineExtraColumns = ctx.hasTable("purchaseOrderLines")
    ? [
        ctx.has("purchaseOrderLines", "expectedAt")
          ? `\nalter table ${ctx.table("purchaseOrderLines")} add column if not exists ${columns(ctx, "purchaseOrderLines")("expectedAt")} timestamptz;`
          : "",
        ctx.has("purchaseOrderLines", "quantityReturned")
          ? `\nalter table ${ctx.table("purchaseOrderLines")} add column if not exists ${columns(ctx, "purchaseOrderLines")("quantityReturned")} ${QUANTITY} not null default 0;`
          : "",
      ].join("")
    : "";

  const countLineExtraColumns = ctx.hasTable("countLines")
    ? [
        ctx.has("countLines", "countedAt")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("countedAt")} timestamptz;`
          : "",
        ctx.has("countLines", "round")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("round")} integer not null default 1;`
          : "",
        ctx.has("countLines", "serialState")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("serialState")} text;`
          : "",
      ].join("")
    : "";

  const originsTable = ctx.hasTable("purchaseOrderLines")
    ? `
create table if not exists ${origins} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  line_id uuid not null,
  document_type text not null,
  document_id text not null,
  line_ref text,
  quantity ${QUANTITY} not null check (quantity > 0),
  received ${QUANTITY} not null default 0 check (received >= 0),
  created_at timestamptz not null default now()
);
alter table ${origins} enable row level security;
${lifecycleGrant(origins)}
create index if not exists bsb_po_line_origins_line_idx on ${origins} (line_id);
create index if not exists bsb_po_line_origins_demand_idx on ${origins} (${tc}, document_type, document_id, line_ref);
create unique index if not exists bsb_po_line_origins_one_open_per_demand_idx
  on ${origins} (${tc}, document_type, document_id, coalesce(line_ref, ''))
  where received < quantity;`
    : "";

  const sr = columns(ctx, "supplierReturns");

  const returnsTable = ctx.hasTable("purchaseOrderLines")
    ? `
create table if not exists ${returns} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  ${sr("purchaseOrder")} uuid not null,
  ${sr("purchaseOrderLine")} uuid not null,
  movement_id uuid,
  quantity ${QUANTITY} not null check (quantity > 0),
  bin_id uuid,
  reason text,
  credit_invoice_id uuid,
  created_at timestamptz not null default now()
);
alter table ${returns} enable row level security;
${lifecycleGrant(returns)}
create index if not exists bsb_supplier_returns_tenant_idx on ${returns} (${tc});
create index if not exists bsb_supplier_returns_line_idx on ${returns} (${sr("purchaseOrderLine")});`
    : "";

  const roundsTable = ctx.hasTable("counts")
    ? `
create table if not exists ${rounds} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  count_id uuid not null,
  round_number integer not null check (round_number >= 1),
  snapshot jsonb not null default '[]'::jsonb,
  started_at timestamptz not null default now(),
  unique (count_id, round_number)
);
alter table ${rounds} enable row level security;
${lifecycleGrant(rounds)}
create index if not exists bsb_stock_count_rounds_tenant_idx on ${rounds} (${tc});`
    : "";

  return `
create table if not exists ${requests} (
  ${tc} ${ctx.idType} not null,
  request_key text not null,
  fn_name text not null,
  fingerprint text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key (${tc}, request_key)
);
alter table ${requests} enable row level security;
${lifecycleGrant(requests)}${homeBinColumn}${serialExtraColumns}${allocationExtraColumns}${poLineExtraColumns}${countLineExtraColumns}${oneAllocIndex}${serialAssetIndex}${originsTable}${returnsTable}${roundsTable}`;
}

/**
 * Contract entries for inventory extension functions (B2, B3, B4, B7, B8, B20,
 * B23, B24).
 */
export function inventoryExtensionContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(ctx.hasTable("levels") && ctx.has("levels", "homeBin")
      ? [
          {
            name: "set_home_bin",
            args: ["{id}", "uuid", "uuid", "uuid"],
            returns: "boolean",
          },
        ]
      : []),
    ...(ctx.hasTable("purchaseOrders") && ctx.hasTable("purchaseOrderLines")
      ? [
          ...(ctx.has("purchaseOrders", "location")
            ? [
                {
                  name: "reconcile_incoming",
                  args: ["{id}", "uuid"],
                  returns: "integer",
                },
                {
                  name: "return_to_supplier",
                  args: [
                    "uuid",
                    "numeric",
                    "uuid",
                    "text",
                    "uuid",
                    "text",
                    "timestamptz",
                  ],
                  returns: "jsonb",
                },
              ]
            : []),
          {
            name: "set_purchase_order_line_origins",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
          {
            name: "trace_purchase_demand",
            args: ["{id}", "text", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "trace_purchase_order_line",
            args: ["uuid"],
            returns: "jsonb",
          },
        ]
      : []),
    {
      name: "available_to_promise",
      args: ["{id}", "uuid", "uuid", "date"],
      returns: "jsonb",
    },
    ...(ctx.hasTable("serials")
      ? [
          {
            name: "add_serial_cost",
            args: ["uuid", "bigint", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
          {
            name: "add_landed_cost",
            args: ["uuid", "bigint", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.hasTable("counts")
      ? [{ name: "start_count_round", args: ["uuid"], returns: "jsonb" }]
      : []),
    ...(serialAssetsOf(ctx) !== null &&
    ctx.installed("assets") &&
    ctx.hasTable("serials")
      ? [
          {
            name: "receive_asset_unit",
            args: [
              "{id}",
              "uuid",
              "uuid",
              "text",
              "jsonb",
              "bigint",
              "text",
              "text",
              "text",
              "timestamptz",
            ],
            returns: "jsonb",
          },
          {
            name: "hand_over_asset_unit",
            args: [
              "uuid",
              "text",
              "text",
              "text",
              "text",
              "text",
              "timestamptz",
            ],
            returns: "jsonb",
          },
          {
            name: "take_back_asset_unit",
            args: [
              "uuid",
              "uuid",
              "text",
              "text",
              "text",
              "text",
              "timestamptz",
            ],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}

/** Whether purchase order templates are enabled and mapped. */
export function purchaseTemplates(ctx: BlockSqlContext): boolean {
  if (!ctx.flag("templates", false) || !ctx.hasTable("purchaseOrders")) {
    return false;
  }

  if (!ctx.installed("templates")) {
    throw new TypeError(
      "blocks.inventory.options.templates needs the templates block",
    );
  }

  return ctx.has("purchaseOrders", "template");
}
