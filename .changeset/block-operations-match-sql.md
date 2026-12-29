---
"better-supabase": patch
---

Block operations now call the SQL functions with arguments those functions have. Until now every operation except `inventory.adjust` failed with PostgREST's "could not find the function" when you passed an `idempotencyKey`, and so did `assets.transfer` with an `expectedVersion`. The key now reaches `adjust_stock` only. For the other operations it works through `claims` in the operation context, and **without `claims` a retry with the same key runs the operation again**.

`bookings.reserve` called a function that doesn't exist. It now calls `hold_booking`, with `service`, `resource`, `starts_at` and `customer` as required input.

The permission, events and errors of each operation now match its SQL function:

- `inventory.receive` checks `inventory.purchase`, `bookings.reserve` checks `bookings.create`, and `assets.transfer`, `assets.assign`, `assets.hold` and `assets.release_hold` check `assets.assign`. They checked the `manage` key of their block. If you grant your own keys to people or agents that run these operations, grant them these keys. The database already asked for them.
- `rentals.check_out` emits `rental.started`, `leases.post_rent` emits `lease.charged` and `contracts.grant_warranty` emits `contract_coverage.activated`. `inventory.count_post`, `contracts.decide_coverage`, `contracts.redecide_coverage` and `subscriptions.change_quantity` list no events, and the subscription operations no longer list `subscription.access_granted` or `subscription.access_revoked`, because their functions record none of these.
- `errors` lists hint codes the function raises, such as `BOOKING_SLOT_UNAVAILABLE` for `bookings.reserve`.
- `assets.transfer` no longer reports `expectedVersion`, because `transfer_asset` can't check one.

`better-supabase config operations` lists the permission each operation checks instead of the block's `manage` key.
