---
"better-supabase": minor
---

Maintenance meters and asset readings are one series, and a wrong reading can be corrected.

- With the `assets` block, a new meter on an asset follows the asset's own readings (`asset_meter_readings`, imports included) in the same unit, and writes its readings back to the asset. Plans count from both. `createMeter` takes `assetUnit` (`null` keeps the meter on its own), and `followAsset` links a meter you already have; existing meters do not change until you call it.
- `correctReading` corrects a reading or takes it back, with a reason. The wrong one stays in the history (`listReadings({ voided: true })`) and no longer blocks later readings or telemetry.
- `replaceMeter` starts a new or reset meter, with a reason. `MaintenanceMeter.total` is the lifetime total, and plans count in it, so a replacement never moves them.
- New events: `maintenance_meter_reading.corrected` and `maintenance_meter.replaced`.

Two behaviours change. `recordReading` now also refuses a late reading that is above the one after it. `ingestTelemetry` writes the latest point per meter instead of the highest, so a spike earlier in a batch is ignored.

`create_maintenance_meter` gets a fifth argument when `assets` is installed; the four-argument function is dropped. Meters you keep in your own table can map the new columns (`assetUnit`, `carried` and the reading columns) to `null` to leave these features out. Run `better-supabase upgrade` and apply the new migration.
