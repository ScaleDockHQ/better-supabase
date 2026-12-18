import type { BlockOf } from "../define-block.ts";
import type { CatalogEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createCatalog } from "./catalog.ts";
import { catalogEvents } from "./events.ts";
import { catalogSqlOptions } from "./options.ts";
import { productInputSchema } from "./schemas.ts";

/** The `catalog` block's manifest (ADR 0029). */
export const catalogBlock: BlockOf<
  "catalog",
  typeof createCatalog,
  CatalogEvents
> = defineBlock({
  name: "catalog",
  sql: ["catalog"],
  options: { catalog: catalogSqlOptions },
  events: catalogEvents,
  create: createCatalog,
  category: "commerce",
  importTarget: [
    "supplier_item",
    "product_identifier",
    "discount_group",
    "discount_rule",
    "party_discount_group",
    "product",
    "product_category",
  ],
  entities: {
    product: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: {
        create: true,
        update: true,
        archive: true,
        restore: true,
        purge: true,
      },
    },
    product_variant: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      offline: "pack",
      emits: {
        create: true,
        update: true,
        archive: true,
        restore: true,
        purge: true,
      },
    },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Products with options, variants and prices in minor units, price lists, a category tree, collections, sales channels, translations per locale, product media and an optional public storefront.",
  recipes: ["product-catalog-grid"],
  schemas: { product: { input: productInputSchema } },
});
