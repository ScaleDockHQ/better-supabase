---
"better-supabase": minor
---

Purchase bills in the invoices block can refer to purchase orders kept in the app's own tables, without the inventory block. Map `tables.purchaseOrders` and `tables.purchaseOrderLines` on the invoices entry, with their columns (order id and organization; the line's order, variant, ordered quantity, received quantity and unit price). `purchaseOrderId` on a bill must then name one of the organization's orders, and the three-way match reads the order's lines. The block never creates or writes those tables. Before, a bill with `purchaseOrderId` failed with `INVOICE_PURCHASE_ORDER_UNSUPPORTED` unless the inventory block was installed.
