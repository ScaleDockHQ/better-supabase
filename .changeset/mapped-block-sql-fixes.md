---
"better-supabase": patch
---

Fix block SQL that failed `supabase db lint` and pgTAP over mapped tables.

- `set_asset_custody`, `release_asset_custody`, `list_asset_custody`,
  `hold_asset` and `release_asset_holds` qualify their columns, so they no
  longer fail with 42702 (`column reference "asset_id" is ambiguous`). The
  stock request guard and `hand_over_asset_unit`, `take_back_asset_unit` and
  `receive_asset_unit` do the same.
- `list_available_rental_assets` matches the app values of every asset status
  except `retired`, so a status map such as
  `{ maintenance: null, retired: "archived" }` renders `status in ('active')`
  instead of a `'retired'` literal the enum lacks (22P02).
- `list_subscription_charges_due` and `close_overdue_subscriptions` match every
  app value of `issued`, so `issued: ["sent", "overdue"]` renders
  `status in ('sent', 'overdue', 'partially_paid')` instead of `'issued'`.
- `receive_asset_unit` no longer calls `upsert_asset`, which the assets block
  doesn't create (42883). It links the `asset.id` you pass or calls
  `create_asset`. `serialAssets: { upsertAsset: "schema.name" }` names your own
  function `(tenant, variant uuid, serial text, asset jsonb)` returning jsonb
  with an `id`; the receipt still posts one stock movement.
- `recount_task_needs` counts open `task_blockers` rows, and a trigger on
  `task_blockers` recounts, so a blocker inserted or released straight in the
  table changes `waiting_on`. A canceled or failed prerequisite no longer keeps
  its dependents blocked; set `needs.canceled: "blocks"` for the old behavior.
- `stock_levels.max_level` is `numeric(20, 6)`, like the other stock
  quantities.
- The operations docs name `defineOperation`, the only export; a list of
  operations is a plain array.
