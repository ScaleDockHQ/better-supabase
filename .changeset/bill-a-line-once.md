---
"better-supabase": patch
---

An invoice never bills more of a line than was received or delivered. `invoice_from_purchase_order` and `invoice_from_sources` now add up a line that `lines` lists more than once. An order and the shipment that delivered it, or an order and units billed earlier through the other, no longer bill the same units twice. `invoice_from_sources` refuses an order or shipment that is listed twice and two time sources that cover the same entry, with `INVOICE_SOURCE_INVALID`.
