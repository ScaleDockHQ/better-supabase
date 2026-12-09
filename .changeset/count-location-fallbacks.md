---
"better-supabase": minor
---

`inventory.options.defaultCountLocation` takes `onUnknown` and `onAmbiguous`, each `"error"` (the default, which refuses such a count as before) or `"default"`. With `onUnknown: "default"` an imported stock count whose location code or id is not in the organization goes to the default location, and with `onAmbiguous: "default"` a count without a location in an organization with more than one active location goes there. Each such count carries the item warning `IMPORT_COUNT_LOCATION_DEFAULTED` with the location it named. `import_stock_count` now always returns a `warnings` array, empty unless a flag applied.
