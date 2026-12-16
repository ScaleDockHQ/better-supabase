# 1415: Maintenance meters follow the readings of their asset

- Status: accepted
- Date: 2026-12-16
- Summary: A meter on an asset reads and writes the asset's own readings, a wrong reading is voided instead of changed, and plans count in a meter's lifetime total

## Context

`assets` keeps readings per asset and unit (`asset_meter_readings`, which
imports fill), and `maintenance` keeps meters with readings of its own. Plans
only looked at the second, so an imported odometer reading never made a service
fall due. A reading could not be corrected: it never went below the one before
it, so one wrong high value blocked every later reading and all telemetry until
someone edited the tables. A replaced meter started at zero and hit the same
check.

## Decision

A meter with an `asset_unit` follows its asset. A trigger on
`asset_meter_readings` writes each reading, change and deletion to the meter,
and the meter's own readings, corrections and replacements go back to the asset
table. `create_maintenance_meter` sets the unit for a new meter on an asset
unless another meter follows it already, and `follow_asset_readings` links or
unlinks a meter that exists. `maintenance` still works without `assets`: the
columns stay empty and the trigger isn't rendered.

`correct_meter_reading` voids a reading with a reason and adds the right one
beside it. Voided readings stay in the history and count nowhere.
`replace_maintenance_meter` adds the old meter's last value to `carried` and
starts again from the new one. Plans count in `carried + reading`, the lifetime
total, so a replacement moves no due date. Both need `maintenance.manage`; a
member with `maintenance.record` may correct a reading they recorded.

## Alternatives considered

- Drop the maintenance readings and read the asset's: one table, but it makes
  `assets` required, and it breaks meters that belong to no asset.
- Make every existing meter follow its asset in the migration: two histories
  would merge without anyone checking that they are the same counter.
- Update a wrong reading in place: shorter, but the history no longer shows what
  a plan was triggered by.

## Consequences

- A late reading must now fit between its neighbours, where it used to be
  accepted at any value.
- Only one meter follows the readings of an asset in one unit.
- A reading written to `asset_meter_readings` directly is copied as it is. The
  check on its neighbours runs only in the maintenance functions, so an import
  never fails on a meter.
