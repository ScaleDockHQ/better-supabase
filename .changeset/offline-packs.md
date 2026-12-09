---
"better-supabase": minor
---

Offline packs: `definePack` from `better-supabase/powersync` declares the block tables a device holds for one job of work (such as a technician's day of work orders with their parts, customer, asset, worksheet, signatures and catalog subset), typed against the blocks' table and column names. `gen.powersync.packs` compiles each pack to one PowerSync sync stream whose tables keep to the rows their select policies let the user read, and `schema.ts` gains `packTables`. `packRoutes` uploads offline edits through the blocks' functions under a conflict rule per table: `last-writer-wins`, `server-wins`, `merge` or `append-only`. `gen.powersync.instances` is optional when the config lists packs, and the entities the example pack needs declare `offline: "pack"`.
