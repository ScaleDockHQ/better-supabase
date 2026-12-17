import type { InventoryEvents } from "../../blocks/inventory/events.ts";
import type { CommerceEventData } from "../../core/block-events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import {
  accountingContributions,
  accountingSourcesSql,
} from "../accounting-sources-sql.ts";
import { link } from "../links.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import {
  sourceTemplateColumnSql,
  templateColumnSql,
} from "../template-rows-sql.ts";
import { purchaseDocuments } from "./document-contributions.ts";
import { inventoryAccountingSources } from "./inventory-accounting.ts";
import {
  addressColumn,
  addressContract,
  addressFunctions,
} from "./inventory-address.ts";
import {
  allocationImportFunctions,
  allocationImportTargets,
} from "./inventory-allocation-import.ts";
import {
  ALLOCATION_TABLES,
  allocationFunctions,
  allocationTable,
} from "./inventory-allocations.ts";
import {
  COUNT_TABLES,
  countContract,
  countFunctions,
  countImportTargets,
  countTables,
} from "./inventory-counts.ts";
import { stockLedger } from "./inventory-ledger.ts";
import {
  inventoryExtensionContract,
  inventoryExtensionFunctions,
  inventoryExtensionTables,
} from "./inventory-extensions.ts";
import { INVENTORY_MACHINES } from "./inventory-machines.ts";
import { inventoryPages } from "./inventory-pages.ts";
import {
  PROCUREMENT_ENTITIES,
  PROCUREMENT_TABLES,
  procurementApprovals,
  procurementContract,
  procurementTables,
  requisitionFunctions,
} from "./inventory-procurement.ts";
import {
  hasOrderTime,
  optionalPurchaseLocation,
  orderHas,
  PURCHASE_ORDER_TIMES,
  purchaseOrderCheckRepairs,
  purchaseOrderContract,
  purchaseOrderMode,
  receivedCheck,
  repeatVariants,
  UNCHECKED_PURCHASE_FUNCTIONS,
} from "./inventory-purchase-lines.ts";
import {
  purchaseOrderFunctions,
  transferFunctions,
} from "./inventory-purchasing.ts";
import { INVENTORY_READS, inventoryReads } from "./inventory-reads.ts";
import { UNCHECKED_ALLOCATION_CONTRACT } from "./inventory-release-transfer.ts";
import {
  reorderClearContract,
  reorderClearFunctions,
} from "./inventory-reorder-clear.ts";
import {
  reorderConstraints,
  reorderValidation,
  VARIANT_REORDER_TABLE,
  variantReorderTable,
} from "./inventory-reorder.ts";
import {
  serialImportFunctions,
  serialImportTargets,
} from "./inventory-serial-import.ts";
import {
  columns,
  locationFunctions,
  locationsOf,
  reservationFunctions,
  stockFunctions,
} from "./inventory-stock.ts";
import {
  QUANTITY,
  TRACKING_TABLES,
  trackingFunctions,
  trackingTables,
} from "./inventory-tracking.ts";
import { inventoryVariantLevels } from "./inventory-variant-levels.ts";
import { OPERATIONS } from "./permissions-model.ts";

type CommerceKey = keyof CommerceEventData;

const stockEvent = (
  subject: string,
  payload: readonly CommerceKey[],
): { readonly subject: string; readonly payload: readonly CommerceKey[] } => ({
  subject,
  payload: ["organizationId", "id", ...payload],
});

const EVENTS: BlockSqlEvents<InventoryEvents> = {
  "stock.adjusted": stockEvent("stock-movements", [
    "variantId",
    "locationId",
    "quantity",
    "reason",
    "available",
  ]),
  "stock.reorder_point_reached": {
    subject: "stock-levels",
    payload: [
      "organizationId",
      "subjectType",
      "subjectId",
      "variantId",
      "locationId",
      "available",
      "reorderPoint",
    ],
  },
  "reservation.created": stockEvent("stock-reservations", [
    "variantId",
    "locationId",
    "quantity",
  ]),
  "reservation.committed": stockEvent("stock-reservations", [
    "variantId",
    "locationId",
    "quantity",
  ]),
  "reservation.released": stockEvent("stock-reservations", [
    "variantId",
    "locationId",
    "quantity",
    "reason",
  ]),
  "allocation.created": stockEvent("stock-allocations", [
    "variantId",
    "locationId",
    "documentType",
    "documentId",
    "quantity",
    "allocated",
  ]),
  "allocation.filled": stockEvent("stock-allocations", [
    "variantId",
    "locationId",
    "documentType",
    "documentId",
    "quantity",
    "allocated",
  ]),
  "allocation.released": stockEvent("stock-allocations", [
    "variantId",
    "locationId",
    "documentType",
    "documentId",
    "quantity",
  ]),
  "allocation.transferred": stockEvent("stock-allocations", [
    "variantId",
    "locationId",
    "documentType",
    "documentId",
    "quantity",
    "toDocumentType",
    "toDocumentId",
  ]),
  "transfer.shipped": stockEvent("stock-transfers", ["from", "to", "status"]),
  "transfer.received": stockEvent("stock-transfers", ["from", "to", "status"]),
  "transfer.cancelled": stockEvent("stock-transfers", ["from", "to", "status"]),
  "purchase_order.returned": stockEvent("purchase-orders", ["quantity"]),
  "purchase_order.created": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.updated": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.placed": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.received": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.cancelled": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.closed": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_order.line_cancelled": stockEvent("purchase-orders", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_requisition.created": stockEvent("purchase-requisitions", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "purchase_requisition.approved": stockEvent("purchase-requisitions", [
    "locationId",
    "status",
    "supplierType",
    "supplierId",
  ]),
  "inventory_receipt.created": stockEvent("inventory-receipts", [
    "purchaseOrderId",
    "locationId",
    "inspectionId",
  ]),
  "purchase_order.status_changed": statusEvent("purchase-orders"),
  "purchase_requisition.status_changed": statusEvent("purchase-requisitions"),
  "transfer.status_changed": statusEvent("stock-transfers"),
  "stock_count.status_changed": statusEvent("stock-counts"),
};

const tenantExport = { tenant: "tenant", export: true } as const;

const NAMES: BlockSqlNames = {
  links: [
    link(
      "fromOrder",
      "conversion",
      "purchase_order",
      "orders",
      "order",
      "purchase_order_from_order",
    ),
  ],
  reads: INVENTORY_READS,
  entities: {
    inventory_location: {
      table: "locations",
      singular: "inventory_location",
      primary: true,
    },
    purchase_order: { table: "purchaseOrders", singular: "purchase_order" },
    ...PROCUREMENT_ENTITIES,
  },
  events: EVENTS,
  options: [
    "receiptInspection",
    "templates",
    "reorder",
    "purchaseOrderFunctions",
    "purchaseSupplier",
    "optionalPurchaseLocation",
    "repeatPurchaseVariants",
    "defaultCountLocation",
    "uncheckedAllocations",
    "releasedAllocations",
    "transferBackorders",
    "mergeTransfers",
    "reorderChecks",
    "closedStatus",
    "overReceipt",
    "lineRates",
    "timeZone",
    "oneAllocationPerLine",
    "serialAssets",
    "incoming",
    "counts",
  ],
  hooks: [
    "before_stock_adjust",
    "after_stock_adjust",
    "before_stock_reserve",
    "after_stock_reserve",
    "before_purchase_order_receive",
    "after_purchase_order_receive",
  ],
  tables: {
    locations: {
      name: "inventory_locations",
      app: {},
      optionalTable: true,
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        code: "code",
        name: "name",
        kind: "kind",
        active: "active",
        address: "address",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: ["address"],
    },
    levels: {
      name: "stock_levels",
      app: {},
      lifecycle: tenantExport,
      columns: {
        tenant: "tenant_id",
        variant: "variant_id",
        location: "location_id",
        onHand: "on_hand",
        reserved: "reserved",
        held: "held",
        incoming: "incoming",
        available: "available",
        reorderPoint: "reorder_point",
        reorderQuantity: "reorder_quantity",
        maxLevel: "max_level",
        reorderSupplierType: "reorder_supplier_type",
        reorderSupplierId: "reorder_supplier_id",
        homeBin: "home_bin",
        updatedAt: "updated_at",
      },
      optional: [
        "maxLevel",
        "reorderSupplierType",
        "reorderSupplierId",
        "homeBin",
      ],
    },
    reservations: {
      name: "stock_reservations",
      app: {},
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        variant: "variant_id",
        location: "location_id",
        quantity: "quantity",
        status: "status",
        referenceType: "reference_type",
        referenceId: "reference_id",
        expiresAt: "expires_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      typed: ["status"],
    },
    transfers: {
      name: "stock_transfers",
      app: {},
      lifecycle: tenantExport,
      optionalTable: true,
      columns: {
        id: "id",
        tenant: "tenant_id",
        from: "from_location_id",
        to: "to_location_id",
        status: "status",
        note: "note",
        createdAt: "created_at",
        shippedAt: "shipped_at",
        receivedAt: "received_at",
      },
      typed: ["status"],
    },
    transferLines: {
      name: "stock_transfer_lines",
      app: {},
      lifecycle: tenantExport,
      optionalTable: true,
      columns: {
        tenant: "tenant_id",
        transfer: "transfer_id",
        variant: "variant_id",
        quantity: "quantity",
        detail: "detail",
      },
    },
    purchaseOrders: {
      name: "purchase_orders",
      app: {
        unused: (ctx) =>
          PURCHASE_ORDER_TIMES.filter((time) => !hasOrderTime(ctx, time)),
      },
      lifecycle: tenantExport,
      optionalTable: true,
      columns: {
        id: "id",
        tenant: "tenant_id",
        location: "location_id",
        supplierType: "supplier_type",
        supplierId: "supplier_id",
        status: "status",
        currency: "currency",
        exchangeRate: "exchange_rate",
        number: "number",
        expectedAt: "expected_at",
        note: "note",
        createdAt: "created_at",
        updatedAt: "updated_at",
        placedAt: "placed_at",
        receivedAt: "received_at",
        closedAt: "closed_at",
        cancelledAt: "cancelled_at",
        shipTo: "ship_to",
        originType: "origin_type",
        originId: "origin_id",
        template: "template_id",
        sourceTemplate: "source_template_id",
      },
      optional: [
        "location",
        "supplierType",
        "supplierId",
        "expectedAt",
        "note",
        "placedAt",
        ...PURCHASE_ORDER_TIMES,
        "exchangeRate",
        "number",
        "shipTo",
        "originType",
        "originId",
        "template",
        "sourceTemplate",
      ],
      yieldsToExtra: [...PURCHASE_ORDER_TIMES],
      typed: ["status"],
    },
    purchaseOrderLines: {
      name: "purchase_order_lines",
      app: {},
      lifecycle: tenantExport,
      optionalTable: true,
      columns: {
        id: "id",
        tenant: "tenant_id",
        order: "purchase_order_id",
        variant: "variant_id",
        quantity: "quantity_ordered",
        received: "quantity_received",
        quantityCanceled: "quantity_canceled",
        taxCode: "tax_code",
        taxRateBps: "tax_rate_bps",
        unitCost: "unit_cost",
        expectedAt: "expected_at",
        quantityReturned: "quantity_returned",
      },
      optional: [
        "quantityCanceled",
        "taxCode",
        "taxRateBps",
        "expectedAt",
        "quantityReturned",
      ],
    },
    purchaseOrderTaxLines: {
      name: "purchase_order_tax_lines",
      app: {},
      lifecycle: tenantExport,
      optionalTable: true,
      columns: {
        id: "id",
        tenant: "tenant_id",
        order: "purchase_order_id",
        taxCode: "tax_code",
        taxRateBps: "tax_rate_bps",
        net: "net",
        tax: "tax",
        gross: "gross",
      },
      optional: ["taxCode"],
    },
    ...PROCUREMENT_TABLES,
    ...TRACKING_TABLES,
    ...ALLOCATION_TABLES,
    ...COUNT_TABLES,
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
    // Last: omitted unless reorder is "variant", so lookups by name reach the others first.
    variantReorder: VARIANT_REORDER_TABLE,
  },
};

/** Inventory's own locations table, when stock doesn't live at assets'. */
function ownLocations(
  ctx: BlockSqlContext,
  read: (table: string) => string,
): string {
  const t = (name: string): string => ctx.table(name);
  const l = columns(ctx, "locations");

  return `
create table if not exists ${t("locations")} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("code")} text not null,
  ${l("name")} text not null check (length(${l("name")}) between 1 and 200),
  ${l("kind")} text not null default 'warehouse' check (${l("kind")} in ('warehouse', 'store', 'virtual')),
  ${l("active")} boolean not null default true,
  ${l("createdAt")} timestamptz not null default now(),
  ${l("updatedAt")} timestamptz not null default now(),
  unique (${l("tenant")}, ${l("code")}),
  unique (${l("id")}, ${l("tenant")})
);
${lockTable(t("locations"), { read: true })}
${read("locations")}
`;
}

function tables(ctx: BlockSqlContext, names: InventoryNames): string {
  if (!ctx.manages) {
    return "";
  }

  const catalog = ctx.of("catalog");
  const variants = `${catalog.table("variants")} (${catalog.col("variants", "id")}) on delete cascade`;
  const t = (name: string): string => ctx.table(name);

  const read = (table: string): string =>
    renderPolicy(
      makePolicy({
        table: t(table),
        name: `${ctx.tableName(table).name}_read`,
        command: "select",
        roles: ["authenticated"],
        using: `${ctx.col(table, "tenant")} in (select ${ctx.scope.ids(names.read)})`,
      }),
      { target: t(table) },
    );

  const lock = (table: string): string => lockTable(t(table), { read: true });

  const loc = locationsOf(ctx);
  const lv = columns(ctx, "levels");
  const r = columns(ctx, "reservations");
  const location = `${loc.table} (${loc.col("id")}) on delete cascade`;
  const transfers = ctx.hasTable("transfers") && ctx.hasTable("transferLines");

  const orders =
    ctx.hasTable("purchaseOrders") && ctx.hasTable("purchaseOrderLines");

  const tr = columns(ctx, "transfers");
  const tl = columns(ctx, "transferLines");
  const po = columns(ctx, "purchaseOrders");
  const pl = columns(ctx, "purchaseOrderLines");
  const pt = columns(ctx, "purchaseOrderTaxLines");

  // A purchase order column an app's table may lack, with its comma.
  const orderColumn = (column: string, type: string): string =>
    orderHas(ctx, column) ? `\n  ${po(column)} ${type},` : "";

  const supplier = orderHas(ctx, "supplierType") && orderHas(ctx, "supplierId");

  // Without its own type column the supplier is always `options.purchaseSupplier`.
  const supplierColumns = supplier
    ? `\n  ${po("supplierType")} text,\n  ${po("supplierId")} text,`
    : purchaseOrderMode(ctx) === undefined
      ? ""
      : `\n  ${po("supplierId")} text,`;

  // The times the app maps, added to a table made before them.
  const times = PURCHASE_ORDER_TIMES.filter((time) => hasOrderTime(ctx, time))
    .map(
      (time) =>
        `\nalter table ${t("purchaseOrders")} add column if not exists ${po(time)} timestamptz;`,
    )
    .join("");

  // Where a drop-ship order goes and the document it came from.
  const shipping = [
    ctx.has("purchaseOrders", "shipTo")
      ? `\n  ${po("shipTo")} jsonb check (${po("shipTo")} is null or jsonb_typeof(${po("shipTo")}) = 'object'),`
      : "",
    ctx.has("purchaseOrders", "originType")
      ? `\n  ${po("originType")} text,`
      : "",
    ctx.has("purchaseOrders", "originId") ? `\n  ${po("originId")} text,` : "",
  ].join("");

  return `${loc.shared ? "" : ownLocations(ctx, read)}
create table if not exists ${t("levels")} (
  ${lv("tenant")} ${ctx.idType} not null,
  ${lv("variant")} uuid not null references ${variants},
  ${lv("location")} uuid not null references ${location},
  ${lv("onHand")} ${QUANTITY} not null default 0,
  ${lv("reserved")} ${QUANTITY} not null default 0 check (${lv("reserved")} >= 0),
  ${lv("held")} ${QUANTITY} not null default 0 check (${lv("held")} >= 0),
  ${lv("incoming")} ${QUANTITY} not null default 0 check (${lv("incoming")} >= 0),
  ${lv("available")} ${QUANTITY} generated always as (${lv("onHand")} - ${lv("reserved")} - ${lv("held")}) stored,
  ${lv("reorderPoint")} ${QUANTITY} check (${lv("reorderPoint")} >= 0),
  ${lv("reorderQuantity")} ${QUANTITY} constraint bsb_stock_levels_reorder_quantity check (${lv("reorderQuantity")} > 0),${reorderColumns(ctx)}
  ${lv("updatedAt")} timestamptz not null default now(),
  primary key (${lv("variant")}, ${lv("location")})
);
create index if not exists stock_levels_location_idx on ${t("levels")} (${lv("location")});
create index if not exists stock_levels_tenant_idx on ${t("levels")} (${lv("tenant")}, ${lv("variant")});${reorderConstraints(ctx, "levels")}
${lockTable(t("levels"), { read: true })}
${read("levels")}
${variantReorderTable(ctx, read, variants, QUANTITY)}
create table if not exists ${t("reservations")} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("variant")} uuid not null references ${variants},
  ${r("location")} uuid not null references ${location},
  ${r("quantity")} ${QUANTITY} not null check (${r("quantity")} > 0),
  ${r("status")} text not null default 'active' check (${r("status")} in ('active', 'committed', 'released', 'expired')),
  ${r("referenceType")} text,
  ${r("referenceId")} text,
  ${r("expiresAt")} timestamptz not null,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  unique (${r("id")}, ${r("tenant")})
);
create index if not exists stock_reservations_active_idx on ${t("reservations")} (${r("expiresAt")}) where ${r("status")} = 'active';
create index if not exists stock_reservations_level_idx on ${t("reservations")} (${r("variant")}, ${r("location")});
create index if not exists stock_reservations_location_idx on ${t("reservations")} (${r("location")});
${lockTable(t("reservations"), { read: true })}
${read("reservations")}
${
  transfers
    ? `
create table if not exists ${t("transfers")} (
  ${tr("id")} uuid primary key default gen_random_uuid(),
  ${tr("tenant")} ${ctx.idType} not null,
  ${tr("from")} uuid not null references ${location},
  ${tr("to")} uuid not null references ${location},
  ${tr("status")} text not null default 'draft' check (${statesCheck(ctx, INVENTORY_MACHINES, "transfers")}),
  ${tr("note")} text,
  ${tr("createdAt")} timestamptz not null default now(),
  ${tr("shippedAt")} timestamptz,
  ${tr("receivedAt")} timestamptz,
  check (${tr("from")} <> ${tr("to")}),
  unique (${tr("id")}, ${tr("tenant")})
);
create index if not exists stock_transfers_from_idx on ${t("transfers")} (${tr("from")});
create index if not exists stock_transfers_to_idx on ${t("transfers")} (${tr("to")});
${lockTable(t("transfers"), { read: true })}
${read("transfers")}

create table if not exists ${t("transferLines")} (
  ${tl("tenant")} ${ctx.idType} not null,
  ${tl("transfer")} uuid not null references ${t("transfers")} (${tr("id")}) on delete cascade,
  ${tl("variant")} uuid not null references ${variants},
  ${tl("quantity")} ${QUANTITY} not null check (${tl("quantity")} > 0),
  -- The lots and serial numbers the transfer took out, so receiving puts the same ones in.
  ${tl("detail")} jsonb,
  primary key (${tl("transfer")}, ${tl("variant")})
);
create index if not exists stock_transfer_lines_variant_idx on ${t("transferLines")} (${tl("variant")});
${lockTable(t("transferLines"), { read: true })}
${read("transferLines")}
`
    : ""
}${
    orders
      ? `
create table if not exists ${t("purchaseOrders")} (
  ${po("id")} uuid primary key default gen_random_uuid(),
  ${po("tenant")} ${ctx.idType} not null,${purchaseTemplates(ctx) ? `\n  ${templateColumnSql(ctx.colName("purchaseOrders", "template"), ctx.of("templates").table("templates"), true)},${ctx.has("purchaseOrders", "sourceTemplate") ? `\n  ${sourceTemplateColumnSql(ctx.colName("purchaseOrders", "sourceTemplate"), ctx.of("templates").table("templates"))},` : ""}` : ""}${orderColumn("location", `uuid${optionalPurchaseLocation(ctx) ? "" : " not null"} references ${location}`)}${supplierColumns}
  ${po("status")} text not null default 'draft' check (${statesCheck(ctx, INVENTORY_MACHINES, "purchaseOrders")}),
  ${po("currency")} char(3) not null check (${po("currency")} ~ '^[A-Z]{3}$'),${ctx.has("purchaseOrders", "exchangeRate") ? `\n  ${po("exchangeRate")} numeric check (${po("exchangeRate")} is null or ${po("exchangeRate")} > 0),` : ""}${ctx.has("purchaseOrders", "number") ? `\n  ${po("number")} text,` : ""}${orderColumn("expectedAt", "timestamptz")}${orderColumn("note", "text")}
  ${po("createdAt")} timestamptz not null default now(),
  ${po("updatedAt")} timestamptz not null default now(),${orderColumn("placedAt", "timestamptz")}${shipping}${supplier ? `\n  check ((${po("supplierType")} is null) = (${po("supplierId")} is null)),` : ""}
  unique (${po("id")}, ${po("tenant")})
);${times}${orderHas(ctx, "location") ? `\ncreate index if not exists ${ctx.naming.rename("purchase_orders_location_idx")} on ${t("purchaseOrders")} (${po("location")});` : ""}
create index if not exists ${ctx.naming.rename("purchase_orders_status_idx")} on ${t("purchaseOrders")} (${po("tenant")}, ${po("status")});${ctx.has("purchaseOrders", "number") ? `\ncreate unique index if not exists ${ctx.naming.rename("purchase_orders_number_idx")} on ${t("purchaseOrders")} (${po("tenant")}, ${po("number")}) where ${po("number")} is not null;` : ""}
${lockTable(t("purchaseOrders"), { read: true })}
${read("purchaseOrders")}

create table if not exists ${t("purchaseOrderLines")} (
  ${pl("id")} uuid primary key default gen_random_uuid(),
  ${pl("tenant")} ${ctx.idType} not null,
  ${pl("order")} uuid not null references ${t("purchaseOrders")} (${po("id")}) on delete cascade,
  ${pl("variant")} uuid not null references ${variants},
  ${pl("quantity")} ${QUANTITY} not null check (${pl("quantity")} > 0),
  ${pl("received")} ${QUANTITY} not null default 0 check (${receivedCheck(ctx)}),${ctx.has("purchaseOrderLines", "quantityCanceled") ? `\n  ${pl("quantityCanceled")} ${QUANTITY} not null default 0 check (${pl("quantityCanceled")} between 0 and ${pl("quantity")}),` : ""}${ctx.has("purchaseOrderLines", "taxCode") ? `\n  ${pl("taxCode")} text,` : ""}${ctx.has("purchaseOrderLines", "taxRateBps") ? `\n  ${pl("taxRateBps")} integer check (${pl("taxRateBps")} between 0 and 100000),` : ""}
  ${pl("unitCost")} bigint not null check (${pl("unitCost")} >= 0)${
    repeatVariants(ctx)
      ? `
);
create index if not exists ${ctx.naming.rename("purchase_order_lines_order_idx")} on ${t("purchaseOrderLines")} (${pl("order")});`
      : `,
  unique (${pl("order")}, ${pl("variant")})
);`
  }
create index if not exists ${ctx.naming.rename("purchase_order_lines_variant_idx")} on ${t("purchaseOrderLines")} (${pl("variant")});
${lockTable(t("purchaseOrderLines"), { read: true })}
${read("purchaseOrderLines")}${
          ctx.hasTable("purchaseOrderTaxLines")
            ? `

-- The tax of a purchase order per tax code and rate, rebuilt from its lines
-- each time the draft is saved. Amounts are minor units of the order's currency.
create table if not exists ${t("purchaseOrderTaxLines")} (
  ${pt("id")} uuid primary key default gen_random_uuid(),
  ${pt("tenant")} ${ctx.idType} not null,
  ${pt("order")} uuid not null references ${t("purchaseOrders")} (${po("id")}) on delete cascade,${ctx.has("purchaseOrderTaxLines", "taxCode") ? `\n  ${pt("taxCode")} text,` : ""}
  ${pt("taxRateBps")} integer not null check (${pt("taxRateBps")} between 0 and 100000),
  ${pt("net")} bigint not null check (${pt("net")} >= 0),
  ${pt("tax")} bigint not null check (${pt("tax")} >= 0),
  ${pt("gross")} bigint not null check (${pt("gross")} >= 0)
);
create index if not exists ${ctx.naming.rename("purchase_order_tax_lines_order_idx")} on ${t("purchaseOrderTaxLines")} (${pt("order")});
${lockTable(t("purchaseOrderTaxLines"), { read: true })}
${read("purchaseOrderTaxLines")}`
            : ""
        }
`
      : ""
  }${procurementTables(ctx, read, lock, variants, location)}${trackingTables(ctx, read, lock)}${allocationTable(ctx, read, lock)}${countTables(ctx, read, lock)}`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const reorder = ctx.option("reorder");

  if (
    reorder !== undefined &&
    reorder !== "location" &&
    reorder !== "variant"
  ) {
    throw new TypeError(
      'blocks.inventory.options.reorder must be "location" or "variant"',
    );
  }

  const names: InventoryNames = {
    scope: ctx.scope,
    fn: (name) => ctx.fn(name),
    manage: ctx.permission("manage", OPERATIONS["inventory.manage"]),
    read: ctx.permission("read", OPERATIONS["inventory.read"]),
    reserve: ctx.permission("reserve", OPERATIONS["inventory.reserve"]),
    purchase: ctx.permission("purchase", OPERATIONS["inventory.purchase"]),
    extras: ctx.hasTable("locations") ? ctx.extraColumns("locations") : [],
  };

  return `${schemaPreamble(ctx)}
-- Stock per catalog variant and location in a unit with decimals: movements
-- posted to the ledger in base units, lots, serial numbers, expiry, bins,
-- weighted average cost, reservations with expiry, allocations with
-- backorders, transfers, purchase requisitions and purchase orders with
-- receiving into goods receipts.
${tables(ctx, names)}${inventoryExtensionTables(ctx)}${stockLedger(ctx, names)}${trackingFunctions(ctx, names)}${allocationFunctions(ctx, names)}${allocationImportFunctions(ctx, names)}${addressColumn(ctx)}${locationFunctions(ctx, names)}${addressFunctions(ctx, names)}${stockFunctions(ctx, names)}${reorderClearFunctions(ctx, names)}${countFunctions(ctx, names)}${serialImportFunctions(ctx, names)}${reservationFunctions(ctx, names)}${transferFunctions(ctx, names)}${purchaseOrderFunctions(ctx, names)}${requisitionFunctions(ctx, names)}${inventoryExtensionFunctions(ctx)}${inventoryReads(ctx)}${inventoryVariantLevels(ctx)}${inventoryPages(ctx)}${accountingSourcesSql(ctx, inventoryAccountingSources(ctx))}`;
}

const ALLOCATION_CONTRACT: readonly BlockSqlContractFunction[] = [
  {
    name: "allocate_stock",
    args: [
      "{id}",
      "uuid",
      "uuid",
      "numeric",
      "text",
      "text",
      "text",
      "boolean",
    ],
    returns: "jsonb",
  },
  {
    name: "fulfill_allocation",
    args: ["uuid", "numeric", "jsonb"],
    returns: "jsonb",
  },
  {
    name: "restore_allocation",
    args: ["uuid", "numeric", "jsonb"],
    returns: "jsonb",
  },
  {
    name: "release_allocations",
    args: ["{id}", "text", "text"],
    returns: "integer",
  },
  { name: "release_allocation", args: ["uuid"], returns: "jsonb" },
  {
    name: "release_line_allocations",
    args: ["{id}", "text", "text", "numeric"],
    returns: "numeric",
  },
  {
    name: "transfer_line_allocations",
    args: ["{id}", "text", "text", "text", "text", "text", "numeric"],
    returns: "numeric",
  },
  {
    name: "transfer_allocation",
    args: ["uuid", "text", "text", "text"],
    returns: "jsonb",
  },
  {
    name: "list_allocations",
    args: ["{id}", "text", "text"],
    returns: "jsonb",
  },
];

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const transfers = ctx.hasTable("transfers") && ctx.hasTable("transferLines");

  return [
    ...addressContract(ctx),
    {
      name: "inventory_overview",
      args: ["{id}", "integer", "integer"],
      returns: "jsonb",
    },
    {
      name: "inventory_levels",
      args: ["{id}", "uuid[]", "uuid"],
      returns: "jsonb",
    },
    {
      name: "inventory_variant_levels",
      args: ["{id}", "uuid[]"],
      returns: "jsonb",
    },
    { name: "inventory_status_counts", args: ["{id}"], returns: "jsonb" },
    {
      name: "list_inventory_movements",
      args: [
        "{id}",
        "uuid",
        "uuid",
        "uuid",
        "uuid",
        "text",
        "text",
        "integer",
        "uuid",
      ],
      returns: "jsonb",
    },
    {
      name: "upsert_location",
      args: ["{id}", "uuid", "text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "set_location_active",
      args: ["uuid", "boolean"],
      returns: "boolean",
    },
    { name: "delete_location", args: ["uuid"], returns: "boolean" },
    {
      name: "adjust_stock",
      args: [
        "uuid",
        "uuid",
        "numeric",
        "text",
        "text",
        "jsonb",
        "text",
        "timestamptz",
      ],
      returns: "jsonb",
    },
    {
      name: "count_stock",
      args: ["uuid", "uuid", "numeric", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "set_reorder_point",
      args: ["uuid", "uuid", "numeric"],
      returns: "boolean",
    },
    {
      name: "set_reorder_quantity",
      args: ["uuid", "uuid", "numeric"],
      returns: "boolean",
    },
    ...(ctx.has("levels", "maxLevel")
      ? [
          {
            name: "set_reorder_maximum",
            args: ["uuid", "uuid", "numeric"],
            returns: "boolean",
          },
        ]
      : []),
    ...(ctx.has("levels", "reorderSupplierType") &&
    ctx.has("levels", "reorderSupplierId")
      ? [
          {
            name: "set_reorder_supplier",
            args: ["uuid", "uuid", "text", "text"],
            returns: "boolean",
          },
        ]
      : []),
    ...reorderClearContract(ctx),
    {
      name: "reserve_stock",
      args: ["uuid", "uuid", "numeric", "text", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "commit_reservation", args: ["uuid"], returns: "jsonb" },
    { name: "release_reservation", args: ["uuid"], returns: "boolean" },
    { name: "expire_reservations", args: ["integer"], returns: "integer" },
    {
      name: "set_stock_item",
      args: ["uuid", "text", "smallint", "text", "boolean", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "upsert_bin",
      args: ["uuid", "uuid", "text", "text", "boolean", "boolean"],
      returns: "jsonb",
    },
    { name: "upsert_lot", args: ["uuid", "text", "date"], returns: "jsonb" },
    { name: "stock_detail", args: ["uuid", "uuid"], returns: "jsonb" },
    {
      name: "pick_serials",
      args: ["uuid", "uuid", "integer", "uuid"],
      returns: "jsonb",
    },
    { name: "expiring_lots", args: ["{id}", "date"], returns: "jsonb" },
    { name: "expire_lots", args: ["{id}", "date"], returns: "integer" },
    { name: "stock_valuation", args: ["uuid"], returns: "jsonb" },
    ...(ctx.hasTable("allocations") ? ALLOCATION_CONTRACT : []),
    ...(ctx.hasTable("allocations") && ctx.flag("uncheckedAllocations", false)
      ? UNCHECKED_ALLOCATION_CONTRACT
      : []),
    ...(transfers
      ? [
          {
            name: "create_transfer",
            args: ["{id}", "uuid", "uuid", "jsonb", "text"],
            returns: "jsonb",
          },
          { name: "ship_transfer", args: ["uuid"], returns: "boolean" },
          { name: "receive_transfer", args: ["uuid"], returns: "boolean" },
          { name: "cancel_transfer", args: ["uuid"], returns: "boolean" },
        ]
      : []),
    ...purchaseOrderContract(ctx),
    ...procurementContract(ctx),
    ...countContract(ctx),
    ...inventoryExtensionContract(ctx),
  ];
}

const REQUIRES = ["memberships", "permissions", "catalog", "ledger"] as const;

function purchaseTemplates(ctx: BlockSqlContext): boolean {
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

export const INVENTORY: BlockSqlDefinition = {
  name: "inventory",
  scopes: ["tenant"],
  title: "Inventory",
  description:
    "Stock per catalog variant and location in a unit with decimals: movements posted to the ledger block, lots, serial numbers, expiry, bins, weighted average cost, reservations with expiry, allocations with backorders, transfers, purchase requisitions with approval, and purchase orders with partial receiving into goods receipts.",
  requires: [...REQUIRES],
  dependencies: (layout) =>
    layout.modules?.["inventory"]?.tables?.["locations"] === null
      ? [...REQUIRES, "assets"]
      : [...REQUIRES],
  integrates: [
    "document-links",
    "outbox",
    "assets",
    "accounting",
    "contacts",
    "approvals",
    "inspections",
    "templates",
    "orders",
    "periods",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 6,
  names: NAMES,
  contributes: {
    "document-links": purchaseDocuments,
    accounting: (own) =>
      accountingContributions(own, inventoryAccountingSources(own)),
    approvals: procurementApprovals,
    imports: (own) => [
      ...countImportTargets(own),
      ...allocationImportTargets(own),
      ...serialImportTargets(own),
    ],
  },
  contract,
  machines: INVENTORY_MACHINES,
  build,
  data: (ctx) =>
    [reorderValidation(ctx), purchaseOrderCheckRepairs(ctx)]
      .filter((part) => part !== "")
      .join("\n"),
  // An app's own security definer trigger calls clear_reorder_supplier, and
  // import_stock_serial calls stock_lot_for as service_role; the Data API
  // calls neither.
  internal: [
    "clear_reorder_supplier",
    "stock_lot_for",
    ...UNCHECKED_PURCHASE_FUNCTIONS,
  ],
};

/** The optional reorder maximum and supplier columns of a stock level. */
function reorderColumns(ctx: BlockSqlContext): string {
  const lv = columns(ctx, "levels");

  const max = ctx.has("levels", "maxLevel")
    ? `\n  ${lv("maxLevel")} ${QUANTITY} constraint bsb_stock_levels_max_level check (${lv("maxLevel")} > 0),`
    : "";

  return ctx.has("levels", "reorderSupplierType") &&
    ctx.has("levels", "reorderSupplierId")
    ? `${max}
  ${lv("reorderSupplierType")} text,
  ${lv("reorderSupplierId")} text,
  constraint bsb_stock_levels_reorder_supplier check ((${lv("reorderSupplierType")} is null) = (${lv("reorderSupplierId")} is null)),`
    : max;
}
