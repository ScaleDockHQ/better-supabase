---
"better-supabase": minor
---

An invoice never bills more of a line than was received or delivered. `invoice_from_purchase_order` and `invoice_from_sources` now add up a line that `lines` lists more than once. An order and the shipment that delivered it, or an order and units billed earlier through the other, no longer bill the same units twice, also when several order lines have the same product. `invoice_from_sources` refuses an order or shipment that is listed twice and two time sources that cover the same entry, with `INVOICE_SOURCE_INVALID`.

An order now bills the units its shipments delivered too, and a shipment goes to every order line of its product instead of the first one. The stock allocation of a shipment line tells whether it and a fulfillment are the same units. Without one, the lower number is billed and the rest comes back in `skipped` with the reason `overlap`. Each entry of `skipped` has a `reason` (`invoiced`, `overlap` or `not_ordered`) and, for the last two, a `quantity`.
