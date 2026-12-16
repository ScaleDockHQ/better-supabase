import type { BlockSqlContext } from "../context.ts";
import type { DocumentContribution } from "../contributions.ts";

import { sqlString } from "../../core/template.ts";
import {
  documentOf,
  documentType,
  storedLink,
  storedOrigin,
} from "../document-type.ts";
import { moduleOperations } from "./permissions-model.ts";

/** One block's `contributes["document-links"]`. */
type Documents = (own: BlockSqlContext) => readonly DocumentContribution[];

export const dealDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "deals",
    entity: "deal",
    read: moduleOperations("deals").read,
  });

export const quoteDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "quotes",
    entity: "quote",
    read: moduleOperations("quotes").read,
    lines: { logical: "lines", parent: "parent", quantity: "quantity" },
    cancel: ["withdrawn"],
    stored: (type) => storedOrigin(own, "quotes", type),
  });

export const orderDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "orders",
    entity: "order",
    read: moduleOperations("orders").read,
    lines: { logical: "orderLines", parent: "order", quantity: "quantity" },
    cancel: ["cancelled"],
    stored: (type) => [
      ...storedOrigin(own, "orders", type, { at: "placedAt" }),
      ...storedKey(
        own,
        "orders",
        "quote",
        type,
        "quotes",
        "quotes",
        "quote",
        "placedAt",
      ),
    ],
  });

export const contractDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "contracts",
    entity: "contract",
    read: moduleOperations("contracts").read,
  });

export const purchaseDocuments: Documents = (own) => [
  ...documentOf(own, {
    logical: "purchaseOrders",
    entity: "purchase_order",
    read: moduleOperations("inventory").read,
    lines: {
      logical: "purchaseOrderLines",
      parent: "order",
      quantity: "quantity",
    },
    cancel: ["cancelled"],
    stored: (type) => storedOrigin(own, "purchaseOrders", type),
  }),
  ...documentOf(own, {
    logical: "requisitions",
    entity: "purchase_requisition",
    read: moduleOperations("inventory").read,
    stored: (type) => {
      if (!own.hasTable("purchaseOrders")) {
        return [];
      }

      const r = (column: string): string =>
        `x.${own.col("requisitions", column)}`;

      return [
        storedLink({
          tenant: r("tenant"),
          from: { type: sqlString(type), id: r("id") },
          to: {
            type: sqlString(
              documentType(own, "purchaseOrders", "purchase_order"),
            ),
            id: r("purchaseOrder"),
          },
          at: own.has("requisitions", "createdAt") ? r("createdAt") : "now()",
          source: `${own.table("requisitions")} x where ${r("purchaseOrder")} is not null`,
        }),
      ];
    },
  }),
];

export const rfqDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "rfqs",
    entity: "rfq",
    read: moduleOperations("rfqs").read,
    stored: (type) => {
      if (
        !own.installed("inventory") ||
        !own.of("inventory").hasTable("purchaseOrders") ||
        !own.has("rfqs", "purchaseOrder")
      ) {
        return [];
      }

      const r = (column: string): string => `x.${own.col("rfqs", column)}`;

      return [
        storedLink({
          tenant: r("tenant"),
          from: { type: sqlString(type), id: r("id") },
          to: {
            type: sqlString(
              documentType(
                own.of("inventory"),
                "purchaseOrders",
                "purchase_order",
              ),
            ),
            id: r("purchaseOrder"),
          },
          at: own.has("rfqs", "createdAt") ? r("createdAt") : "now()",
          source: `${own.table("rfqs")} x where ${r("purchaseOrder")} is not null`,
        }),
      ];
    },
  });

export const invoiceDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "invoices",
    entity: "invoice",
    read: moduleOperations("invoices").read,
    lines: { logical: "lines", parent: "parent", quantity: "quantity" },
    cancel: ["void"],
    stored: (type) => [
      ...storedLineSources(own, type),
      ...storedOrigin(own, "invoices", type, {
        fixed: own.installed("quotes")
          ? documentType(own.of("quotes"), "quotes", "quote")
          : "quote",
      }),
      ...(own.has("invoices", "original")
        ? storedKeyOf(own, "invoices", "original", type, type)
        : []),
      ...storedKey(
        own,
        "invoices",
        "purchaseOrder",
        type,
        "inventory",
        "purchaseOrders",
        "purchase_order",
      ),
    ],
  });

export const paymentDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "payments",
    entity: "payment",
    read: moduleOperations("payments").read,
    cancel: ["failed", "cancelled"],
    stored: (type) => {
      const p = (column: string): string => `x.${own.col("payments", column)}`;

      return [
        storedLink({
          tenant: p("tenant"),
          from: { type: p("subjectType"), id: p("subjectId") },
          to: { type: sqlString(type), id: p("id") },
          at: own.has("payments", "createdAt") ? p("createdAt") : "now()",
          source: `${own.table("payments")} x where ${p("subjectType")} is not null and ${p("subjectId")} is not null`,
        }),
      ];
    },
  });

export const employeeDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "employees",
    entity: "employee",
    read: moduleOperations("employees").read,
    stored: (type) => storedOrigin(own, "employees", type),
  });

export const hiringDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "applications",
    entity: "application",
    read: moduleOperations("hiring").read,
  });

export const caseDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "cases",
    entity: "case",
    read: moduleOperations("cases").read,
  });

export const taskDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "items",
    entity: "task",
    read: moduleOperations("tasks").read,
  });

export const pickListDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "lists",
    entity: "pick_list",
    read: moduleOperations("warehouse").read,
  });

export const workOrderDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "workOrders",
    entity: "work_order",
    read: moduleOperations("dispatch").read,
    cancel: ["cancelled"],
  });

export const timeEntryDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "entries",
    entity: "time_entry",
    read: moduleOperations("time-entries").read,
  });

export const shipmentDocuments: Documents = (own) =>
  documentOf(own, {
    logical: "shipments",
    entity: "shipment",
    read: moduleOperations("shipments").read,
    cancel: ["cancelled"],
  });

/** The lineage of an id column that points at a table of one known type. */
function storedKeyOf(
  own: BlockSqlContext,
  logical: string,
  column: string,
  type: string,
  fromType: string,
  at = "createdAt",
): readonly string[] {
  const c = (name: string): string => `x.${own.col(logical, name)}`;

  return [
    storedLink({
      tenant: c("tenant"),
      from: { type: sqlString(fromType), id: c(column) },
      to: { type: sqlString(type), id: c("id") },
      at: own.has(logical, at) ? c(at) : "now()",
      source: `${own.table(logical)} x where ${c(column)} is not null`,
    }),
  ];
}

/** `storedKeyOf` for a column that points at another block's table. */
function storedKey(
  own: BlockSqlContext,
  logical: string,
  column: string,
  type: string,
  block: string,
  table: string,
  entity: string,
  at?: string,
): readonly string[] {
  if (!own.has(logical, column)) {
    return [];
  }

  const other =
    own.installed(block) && own.of(block).hasTable(table)
      ? own.of(block)
      : undefined;

  return storedKeyOf(
    own,
    logical,
    column,
    type,
    other === undefined ? entity : documentType(other, table, entity),
    at,
  );
}

/**
 * What `invoice_from_sources` billed: the quantity of each order line, and the
 * shipments and time entries. A shipment's line also takes from its order
 * line.
 */
function storedLineSources(
  own: BlockSqlContext,
  type: string,
): readonly string[] {
  const out: string[] = [];
  const to = (id: string) => ({ type: sqlString(type), id });

  if (own.hasTable("lineSources") && own.installed("orders")) {
    const orders = own.of("orders");
    const s = (column: string): string => `x.${own.col("lineSources", column)}`;
    const table = own.table("lineSources");

    const order = {
      type: sqlString(documentType(orders, "orders", "order")),
      id: own.has("lineSources", "orderLine")
        ? `l.${orders.col("orderLines", "order")}`
        : s("sourceId"),
    };

    if (own.has("lineSources", "orderLine")) {
      out.push(
        storedLink({
          tenant: s("tenant"),
          from: order,
          fromLine: s("orderLine"),
          to: to(s("invoice")),
          quantity: `sum(${s("quantity")})`,
          at: `min(${s("createdAt")})`,
          source: `${table} x join ${orders.table("orderLines")} l on l.${orders.col("orderLines", "id")} = ${s("orderLine")}
    group by ${s("tenant")}, ${order.id}, ${s("orderLine")}, ${s("invoice")}`,
        }),
      );
    } else {
      out.push(
        storedLink({
          tenant: s("tenant"),
          from: order,
          to: to(s("invoice")),
          at: `min(${s("createdAt")})`,
          source: `${table} x where ${s("source")} = 'order' group by ${s("tenant")}, ${order.id}, ${s("invoice")}`,
        }),
      );
    }

    if (own.installed("shipments")) {
      out.push(
        storedLink({
          tenant: s("tenant"),
          from: {
            type: sqlString(
              documentType(own.of("shipments"), "shipments", "shipment"),
            ),
            id: s("sourceId"),
          },
          to: to(s("invoice")),
          at: `min(${s("createdAt")})`,
          source: `${table} x where ${s("source")} = 'shipment' group by ${s("tenant")}, ${s("sourceId")}, ${s("invoice")}`,
        }),
      );
    }
  }

  if (
    own.installed("billable-time") &&
    own.installed("time-entries") &&
    own.of("billable-time").hasTable("billed")
  ) {
    const time = own.of("billable-time");
    const b = (column: string): string => `x.${time.col("billed", column)}`;

    out.push(
      storedLink({
        tenant: b("tenant"),
        from: {
          type: sqlString(
            documentType(own.of("time-entries"), "entries", "time_entry"),
          ),
          id: b("entry"),
        },
        to: to(b("invoice")),
        at: time.has("billed", "createdAt") ? b("createdAt") : "now()",
        source: `${time.table("billed")} x`,
      }),
    );
  }

  return out;
}
