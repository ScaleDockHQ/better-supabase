---
"better-supabase": minor
---

The inventory block's purchase order functions fit tables and checks an app already has:

- `purchaseOrderFunctions: "unchecked"` renders them under `_unchecked` names, without a permission check and for the service role only, so your own `security definer` function can call them after its own check.
- `purchaseSupplier` covers a supplier column without a type, such as a `uuid`, and `optionalPurchaseLocation` an order without a location.
- `overReceipt: "confirm"` accepts more than was ordered on a receipt line with `allowOverReceipt`. With any `overReceipt` a received order takes another delivery.
- `permissions` takes a key per step (`purchaseCreate`, `purchaseUpdate`, `purchasePlace`, `purchaseReceive`, `purchaseCancel`, `purchaseClose`), and `columns.purchaseOrders` takes `receivedAt`, `closedAt` and `cancelledAt`.
- `savePurchaseOrder` takes `exchangeRate` and `fields`, and a draft can have no lines. Placing an empty order fails with `INVENTORY_PURCHASE_ORDER_EMPTY`.
- A receipt line takes its own `locationId`, and one order line can come in on several receipt lines. A receipt in another currency than the variant's costing converts its cost at the order's exchange rate.
- Closing an order short now records what was still owed as the canceled quantity of its lines.

Awarding an RFQ into a purchase order is now refused when `purchaseOrderFunctions` leaves those functions out. It called a function that wasn't there.

`upsert_purchase_order` has a new `exchange_rate` argument. The generated SQL drops the old signature, so declare any grant of your own on it again.
