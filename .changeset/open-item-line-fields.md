---
"better-supabase": minor
---

The invoices block takes `options.openItemLine` (`{ description?, fields? }`, the shape of `depositLine`) for the one line the `open_item` import writes per open balance. With `fields`, an invoice line table that has a required column of its own, such as a line type, no longer refuses every open item.
