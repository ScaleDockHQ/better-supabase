---
"better-supabase": patch
---

Block operations accept an `idempotencyKey`, and `bookings.reserve` works. A call with an `idempotencyKey` failed with "Could not find the function" for every block operation except `inventory.adjust`, because the key was sent to SQL functions without an `idempotency_key` argument. The key now goes to `adjust_stock` only, and works for the other operations when the operation context has `claims`. Without `claims` they ignore the key, so pass `claims` where a retry must not run twice. `bookings.reserve` called `reserve_booking`, which doesn't exist, and now calls `hold_booking`: its input is `service`, `resource`, `starts_at` and `customer`, with `confirm` and `party` optional.
