---
"better-supabase": minor
---

Creating or changing a purchase order, a shift or a request for quotation is recorded in the outbox: `purchase_order.created`, `purchase_order.updated`, `shift.updated` and `rfq.updated`. Run `better-supabase upgrade` to get them. A consumer of `purchase_order.*`, `shift.*` or `rfq.*` receives these events too. `savePurchaseOrder` takes an `idempotencyKey`, with the `idempotency` option on `createInventory`.
