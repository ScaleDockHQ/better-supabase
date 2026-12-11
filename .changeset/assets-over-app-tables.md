---
"better-supabase": minor
---

The `assets` block runs over an app's own asset tables. The `owner` option adds a typed owner column with a foreign key and an `asset_ownerships` history kept in step with it, read through `ownershipHistory` and `ownedBy`. Locations are optional, a location table without a parent column is a flat list, `kind` can be mapped to `null`, and the `statuses` option adds statuses of your own. Assignments record a loan's `expectedReturnOn`, `conditionOut` and `conditionIn`, and `acknowledge` sets `acknowledgedAt` and records `asset.acknowledged`. Run `better-supabase upgrade` and generate a migration: `assets@2` adds four nullable columns to `asset_assignments`.
