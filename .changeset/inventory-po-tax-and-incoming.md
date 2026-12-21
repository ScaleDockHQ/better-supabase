---
"better-supabase": patch
---

The inventory block now validates and writes mapped `purchaseOrderLines.taxRateBps` (including `lineRates: "percent"`) and `taxCode` columns even when `purchaseOrderTaxLines` is mapped to `null`, while keeping summary tax lines and `purchase_order_tax_lines` conditional on that table. `invoice_from_purchase_order` reads mapped purchase order line tax rates through `lineRates`, and `reconcile_incoming` and `available_to_promise` now use mapped `purchaseOrders.status` values, subtract `quantityCanceled`, and insert missing `stock_levels` rows with positive incoming stock while clearing stale ones.
