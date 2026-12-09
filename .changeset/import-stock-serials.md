---
"better-supabase": minor
---

The inventory block adds a `stock_serial` import target. It loads serial number history (`out` and `scrapped` rows) for lookup and warranty, and checks that imported `in_stock` serials match the serials opening stock or a count already put in stock, without moving stock.
