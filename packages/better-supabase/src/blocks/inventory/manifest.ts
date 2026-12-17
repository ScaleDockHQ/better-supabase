import type { BlockOf } from "../define-block.ts";
import type { InventoryEvents } from "./events.ts";

import { blockLink } from "../composition.ts";
import { defineBlock } from "../define-block.ts";
import { inventoryEvents } from "./events.ts";
import { createInventory } from "./inventory.ts";
import {
  stockBinListSurface,
  stockLevelListSurface,
  stockLocationListSurface,
  stockLotListSurface,
  stockMovementListSurface,
} from "./lists.ts";
import { inventorySqlOptions } from "./options.ts";

/** The `inventory` block's manifest (ADR 0029). */
export const inventoryBlock: BlockOf<
  "inventory",
  typeof createInventory,
  InventoryEvents
> = defineBlock({
  name: "inventory",
  sql: ["inventory"],
  options: { inventory: inventorySqlOptions },
  events: inventoryEvents,
  create: createInventory,
  category: "commerce",
  importTarget: ["stock_count", "stock_allocation", "stock_serial"],
  links: [
    blockLink(
      "fromOrder",
      "conversion",
      "purchase_order",
      "orders",
      "order",
      "purchase_order_from_order",
    ),
  ],
  entities: {
    inventory_location: {
      ...stockLocationListSurface,
      mutability: "read-only",
    },
    inventory_bin: { ...stockBinListSurface, mutability: "read-only" },
    inventory_level: { ...stockLevelListSurface, mutability: "read-only" },
    inventory_movement: {
      ...stockMovementListSurface,
      mutability: "read-only",
    },
    inventory_lot: { ...stockLotListSurface, mutability: "read-only" },
    purchase_order: {
      mutability: "editable",
      expectedVersion: true,
      emits: { create: true, update: true },
      idempotent: ["create"],
    },
    purchase_requisition: {
      mutability: "state-machine",
      emits: { create: true },
      idempotent: ["create"],
    },
    inventory_receipt: {
      mutability: "append-only",
      emits: { create: true },
      idempotent: ["create"],
    },
  },
  concerns: ["lifecycle"],
  description:
    "Stock per catalog variant and location in a unit with decimals: movements posted to the ledger block, lots, serial numbers, expiry, bins, weighted average cost, reservations with expiry, allocations with backorders, transfers, purchase requisitions with approval, and purchase orders with partial receiving into goods receipts.",
  recipes: ["inventory-table"],
});
