import { describe, expect, it } from "vitest";

import {
  fakeSupplierCatalog,
  supplierCatalogOf,
} from "../../../src/blocks/procurement/index.ts";
import { money } from "../../../src/commerce/money.ts";

const ITEMS = [
  {
    sku: "BP-1",
    name: "Brake pad set",
    brand: "Bosch",
    price: money(4250n, "EUR"),
    stock: 3,
    partNumber: "0986",
  },
  { sku: "OF-2", name: "Oil filter", brand: "Mann", price: money(895n, "EUR") },
];

describe("supplier catalog port", () => {
  it("searches by name, sku, brand and part number", async () => {
    const catalog = supplierCatalogOf(fakeSupplierCatalog({ items: ITEMS }));

    expect(await catalog.search({ text: "brake" })).toHaveLength(1);
    expect(await catalog.search({ text: "MANN" })).toHaveLength(1);
    expect(await catalog.search({ text: "0986" })).toHaveLength(1);
    expect(await catalog.search({})).toHaveLength(2);
    expect(await catalog.search({ limit: 1 })).toHaveLength(1);
  });

  it("orders for a work order at the catalog price and logs the order", async () => {
    const catalog = fakeSupplierCatalog({ items: ITEMS });

    const receipt = await catalog.order({
      workOrderId: "wo-1",
      lines: [{ sku: "BP-1", quantity: 2 }],
    });

    expect(receipt.status).toBe("accepted");
    expect(receipt.orderNumber).toBe("fake-1");
    expect(receipt.lines[0]?.price).toEqual(money(4250n, "EUR"));
    expect(catalog.orders).toHaveLength(1);
  });

  it("rejects unknown articles and orders beyond the stock", async () => {
    const catalog = fakeSupplierCatalog({ items: ITEMS });

    expect(
      await catalog.order({
        workOrderId: "wo-1",
        lines: [{ sku: "ZZ", quantity: 1 }],
      }),
    ).toMatchObject({ status: "rejected", message: "unknown article ZZ" });
    expect(
      await catalog.order({
        workOrderId: "wo-1",
        lines: [{ sku: "BP-1", quantity: 4 }],
      }),
    ).toMatchObject({ status: "rejected" });
    expect(catalog.orders).toHaveLength(0);
  });

  it("refuses a catalog of another API version", () => {
    expect(() =>
      supplierCatalogOf({ apiVersion: 3, name: "x" } as never),
    ).toThrow(/API 3/u);
  });
});
