import type { Money } from "../../commerce/money.ts";

import { portOf } from "../../core/block-helpers.ts";

/** A part in a supplier's catalog, such as a wholesaler's or a manufacturer's. */
export interface SupplierCatalogItem {
  /** The supplier's article number. */
  readonly sku: string;
  readonly name: string;
  /** The brand or manufacturer. */
  readonly brand?: string;
  /** What the garage pays per unit, in minor units. */
  readonly price: Money;
  /** Units the supplier has in stock; left out when it doesn't say. */
  readonly stock?: number;
  /** The days from order to delivery, when the supplier says. */
  readonly leadDays?: number;
  /** The manufacturer's own part number, for matching with the catalog block. */
  readonly partNumber?: string;
}

export interface SupplierCatalogQuery {
  /** Free text, an article number or a part number. */
  readonly text?: string;
  /** Restricts the search to parts that fit this vehicle's plate. */
  readonly plate?: string;
  /** Default 25. */
  readonly limit?: number;
}

export interface SupplierOrderLine {
  readonly sku: string;
  readonly quantity: number;
}

/** What the garage sends the supplier. */
export interface SupplierOrderRequest {
  /**
   * The work order the parts are for. The supplier prints it on the delivery
   * note, so the part reaches the right job.
   */
  readonly workOrderId: string;
  readonly lines: readonly SupplierOrderLine[];
  /** The garage's own reference for the order, such as a purchase order number. */
  readonly reference?: string;
}

/** How the supplier answered. */
export interface SupplierOrderReceipt {
  readonly status: "accepted" | "rejected";
  /** The supplier's order number, for an accepted order. */
  readonly orderNumber?: string;
  /** The lines the supplier took, with the price it will charge. */
  readonly lines: readonly (SupplierOrderLine & { readonly price: Money })[];
  /** Why the supplier refused the order or some lines of it. */
  readonly message?: string;
}

/**
 * The port to a supplier's online catalog and ordering. An adapter package
 * implements it per wholesaler; `fakeSupplierCatalog` serves tests. A refusal
 * from the supplier comes back as `status: "rejected"`, not as a throw.
 */
export interface SupplierCatalogPort {
  readonly apiVersion: 1;
  readonly name: string;
  search(query: SupplierCatalogQuery): Promise<readonly SupplierCatalogItem[]>;
  order(request: SupplierOrderRequest): Promise<SupplierOrderReceipt>;
}

/** Checks the catalog's `apiVersion` before using it. */
export function supplierCatalogOf(
  catalog: SupplierCatalogPort,
): SupplierCatalogPort {
  portOf(`supplier catalog "${catalog.name}"`, "supplier catalog", catalog);

  return catalog;
}

/** What `fakeSupplierCatalog` takes. */
export interface FakeSupplierCatalogOptions {
  readonly items?: readonly SupplierCatalogItem[];
}

export interface FakeSupplierCatalog extends SupplierCatalogPort {
  /** The orders it accepted, in order. */
  readonly orders: readonly SupplierOrderRequest[];
}

/** An in-memory catalog: text matches the name, sku, brand and part number. */
export function fakeSupplierCatalog(
  options: FakeSupplierCatalogOptions = {},
): FakeSupplierCatalog {
  const items = options.items ?? [];
  const orders: SupplierOrderRequest[] = [];

  return {
    apiVersion: 1,
    name: "fake",
    orders,
    search: ({ text, limit = 25 }) => {
      const needle = text?.trim().toLowerCase() ?? "";

      return Promise.resolve(
        items
          .filter(
            (item) =>
              needle === "" ||
              [item.sku, item.name, item.brand, item.partNumber].some((field) =>
                field?.toLowerCase().includes(needle),
              ),
          )
          .slice(0, limit),
      );
    },
    order: (request) => {
      const bySku = new Map(items.map((item) => [item.sku, item]));

      const unknown = request.lines.find((line) => !bySku.has(line.sku));

      if (unknown !== undefined) {
        return Promise.resolve({
          status: "rejected",
          lines: [],
          message: `unknown article ${unknown.sku}`,
        });
      }

      const short = request.lines.find((line) => {
        const stock = bySku.get(line.sku)?.stock;

        return stock !== undefined && stock < line.quantity;
      });

      if (short !== undefined) {
        return Promise.resolve({
          status: "rejected",
          lines: [],
          message: `not enough stock of ${short.sku}`,
        });
      }

      orders.push(request);

      return Promise.resolve({
        status: "accepted",
        orderNumber: `fake-${orders.length}`,
        lines: request.lines.map((line) => ({
          ...line,
          // SAFETY: every SKU was checked against bySku above, so the lookup finds an item.
          price: bySku.get(line.sku)!.price,
        })),
      });
    },
  };
}
