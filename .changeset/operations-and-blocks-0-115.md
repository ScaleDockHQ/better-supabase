---
"better-supabase": minor
---

Add `better-supabase/operations` (O1 to O8), expand the commerce, asset, rental,
lease, booking and service blocks, add the `owner-statements` block, and clear
write-safety gaps for `assets`, `catalog`, `inventory` and `invoices`.

### Operations and code generation

- Add `better-supabase/operations` with `defineOperation`, `defineOperations`
  and `blockOperations`, plus projections in `better-supabase/next`,
  `better-supabase/server`, `better-supabase/mcp` and `better-supabase/ai-sdk`,
  and the `better-supabase config operations` CLI command.
- Extend `state-machine` with declared `actions`, `status_state` action
  evaluation, batch `status_states`, `run_action` and `status_action_requests`.
- Add `isRaised`, `@bsb raises=` metadata in `Functions[Name]["Errors"]`, and
  `gen.functionWrappers` and `gen.events`.
- Add `record_overview` in `subjects` and ten new SQL lifecycle hooks across
  `inventory`, `assets`, `rentals` and `leases`.

### Blocks

- `inventory`: add `stock_requests` idempotency, period checks via `timeZone`,
  `serialAssets` lifecycle functions, `add_serial_cost` and `add_landed_cost`,
  purchase order line origins and pegging, `reconcile_incoming`, count rounds
  and `counted_at`, `available_to_promise`, `home_bin` and `return_to_supplier`.
- `outbox` and `tasks`: add partial acknowledgement in `relay()`, per-tenant
  isolation (`isolateTenants`), keyset-paged dead letters and replay,
  `keyRetention`, external `task_blockers` and multiple `task_holds`.
- `assets` and `catalog`: add `asset_custody`, `tradingLifecycle()`,
  `asset_holds` exclusion calendar, `catalog_listings`, supplier catalog batch
  upsert and paging, `find_variants_by_code` and `explode_bundle`.
- `rentals`, `leases`, `bookings` and `owner-statements`: add `rental_extras`,
  `rental_handovers`, `public_rental_availability`, `lease_indexations`,
  `lease_parties`, `lease_rent_free_periods`, due-event runners and the new
  `better-supabase/blocks/owner-statements` block.
- `imports`, `contracts`, `warranty`, `maintenance`, `subscriptions` and
  `stored-value`: add `hash` on `ImportItem` and `SourceItem`, `pullFile`,
  `coverage_decisions`, `invoice_warranty_claim`, `contract_assets` and
  `maintenance_task_runs`, subscription origins and quantity changes, and
  `stored_value_products`.
- Declare `expectedVersion` and `idempotent: ["create"]` on `assets`,
  `catalog` and `inventory` entities.

### Breaking changes

1. Outbox event keys (O5): `blocks.<name>.events` now emits deterministic event
   keys from the entity, action and event id.
2. Outbox tenant isolation (B5): `blocks.outbox.options.isolateTenants` now
   defaults to `true`. Set `isolateTenants: false` to restore global
   cross-tenant ordering when a tenant fails.
3. Stock count variance (B8): count lines now compute variance against
   movements up to `counted_at` so stock moved between snapshot and count is
   not booked twice.
