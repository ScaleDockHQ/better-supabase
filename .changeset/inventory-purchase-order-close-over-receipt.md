---
"better-supabase": minor
---

The inventory block takes three purchase order options, off by default. `closedStatus: true` adds the `closed` status and `closePurchaseOrder`, which closes a placed order short and stops counting what it still owes as incoming. `overReceipt` lets a line receive more than it owes, without a limit (`true`) or up to a tolerance in percent. `lineRates: "percent"` writes the tax rate of each line to your own lines table as a percentage.
