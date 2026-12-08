---
"better-supabase": minor
---

The inventory block's new `reorder: "variant"` option keeps one reorder setting per variant across its locations in `stock_reorder_settings`: the four reorder setters write it when `locationId` is `null`, `stock.reorder_point_reached` fires without a `locationId` when the summed stock reaches it, `overview` returns `lowVariants` and `lowVariantCount`, and `variantPage` rows return `reorderPoint`, `reorderQuantity`, `maxLevel`, the supplier, `suggestedQuantity` and `status`. A location's own setting still decides only its level. Without the option the generated SQL does not change apart from the new overview fields, which are empty.

The inventory block's new `purchaseOrderFunctions: false` option leaves out every purchase order function (here and in the orders and manufacturing blocks) so purchase orders in tables of your own are only read, and their `location`, `supplierType`, `supplierId`, `expectedAt`, `note` and `placedAt` columns can be mapped to `null`. The new `repeatPurchaseVariants: true` option drops the unique key on order and variant of the block's own purchase order lines. Placing and cancelling an order now sum its lines per variant, so mapped order lines that repeat a variant no longer fail.

The invoices block's new `matchVariantColumn` option names the variant column of a mapped bill lines table for the three-way match, for lines that keep the product and the variant apart.

A level's `suggestedQuantity` without a maximum level is now its reorder quantity instead of `0`.
