---
"better-supabase": patch
---

The permission, events and errors that each block operation declares now match its SQL function:

- `inventory.receive` checks `inventory.purchase`, `bookings.reserve` checks `bookings.create`, and `assets.transfer`, `assets.assign`, `assets.hold` and `assets.release_hold` check `assets.assign`. They checked the `manage` key of their block. If you grant your own keys to people or agents that run these operations, grant them these keys. The database already asked for the inventory and asset keys. For `bookings.reserve` it also accepts `bookings.manage`, so a role with that key and without `bookings.create` could book before and is now refused when you pass an `authorizer`.
- `rentals.check_out` emits `rental.started`, `leases.post_rent` emits `lease.charged` and `contracts.grant_warranty` emits `contract_coverage.activated`. `inventory.count_post`, `contracts.decide_coverage`, `contracts.redecide_coverage` and `subscriptions.change_quantity` list no events, and the subscription operations no longer list `subscription.access_granted` or `subscription.access_revoked`, because their functions record none of these.
- `errors` lists hint codes the function raises, such as `RENTAL_STATUS_INVALID` for `rentals.check_out`.

`assets.transfer` no longer reports `expectedVersion`, and a call with one no longer fails with "Could not find the function". `transfer_asset` can't check a version, so the value is ignored.
