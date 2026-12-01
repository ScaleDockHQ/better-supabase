---
"better-supabase": minor
---

The `billing` module reads the tables of Stripe Sync Engine 1.x (`@stripe/sync-engine` 1.0.32, now `SPEC_PINS.stripeSyncEngine`) as well as 0.48's. Every read turns a 1.x row into the Stripe object from `_raw_data` with the row's columns over it, so seat sync, `status`, `overview` and `changePlan` no longer fail with `operator does not exist: jsonb = text` on 1.x, and fields that 1.x keeps only in `_raw_data` (an item's `current_period_end`, an invoice's `parent`) reach the platform reads. Subscription items the engine marked `deleted` are skipped, on 0.48 as well. Run `better-supabase upgrade` to move the module to version 6. The Billing page lists what an app changes when it moves its engine from 0.48 to 1.x, including the schema reset on 1.x's first migration and the entitlements event that 1.0.32's `processWebhook` skips.
