# 1455: Maintain one shared hold calendar per asset across blocks

- Status: accepted
- Date: 2026-12-17
- Summary: Add `blocks.assets.options.holds` with `asset_holds`, a `btree_gist` exclusion constraint, availability queries and expiry.

## Context

Rentals, leases, bookings, sales reservations and workshop maintenance each
tracked their own schedules, allowing the same physical asset to be double
booked across blocks.

## Decision

Add `options.holds` to `assets` (`src/sql/modules/assets-custody-holds.ts`)
creating `asset_holds` with a `tstzrange` exclusion constraint on blocking
kinds (raising `ASSET_HELD`), plus `hold_asset`, `release_asset_hold`,
`release_asset_holds`, `asset_available`, `list_asset_holds`,
`list_available_assets`, `expire_asset_holds` and `backfill_asset_holds`.

## Alternatives considered

Checking every scheduling block's table from every other block was rejected
because it creates N-squared coupling between optional blocks.

## Consequences

Any block that reserves an asset writes a hold in `asset_holds`, and
`list_available_assets` answers availability across all blocks in one query.
