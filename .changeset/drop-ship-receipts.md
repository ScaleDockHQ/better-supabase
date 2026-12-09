---
"better-supabase": minor
---

Receiving a drop-ship purchase order now fulfills the sales order it came from instead of adding stock. With the orders and inventory blocks installed, `receivePurchaseOrder` on a purchase order that `purchaseOrderFromOrder` drafted moves no stock: each received quantity is fulfilled on the order's open lines of that variant in a shipped fulfillment, the stock those lines held is released, and the order becomes `fulfilled` once every line is. Before, the receipt added the goods to the warehouse's stock although the supplier had shipped them to the customer, and the order stayed open.
