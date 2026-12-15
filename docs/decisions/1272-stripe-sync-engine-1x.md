# 1272: Read Stripe Sync Engine 1.x tables, and keep reading 0.48's

- Status: superseded by 1282
- Date: 2026-12-01
- Summary: Read Stripe Sync Engine 1.x tables, and keep reading 0.48 (superseded by 1282)

## Context

The `billing` and `entitlements` modules read the `stripe` schema that the
Stripe Sync Engine writes, pinned to `@supabase/stripe-sync-engine` 0.48.5
(`SPEC_PINS.stripeSyncEngine`). That package is frozen. The engine moved to
`github.com/stripe/sync-engine` and ships as `@stripe/sync-engine`; 1.0.32 is
the latest release and has no git tag. It was built from commit `f6747ea`,
which is on no branch, so the npm tarball is the source. The default branch,
`dev`, is an unreleased rewrite with another table shape.

1.0.32 changes the table shape. Its bootstrap migration
(`dist/migrations/0000_initial_migration.sql`) creates only the sync metadata
tables. `runMigrations` then fetches Stripe's OpenAPI spec for
`stripeApiVersion` (default `2020-08-27`; the version must be a bare
`YYYY-MM-DD`) and creates every object table as `_raw_data jsonb`,
`_last_synced_at`, `_updated_at`, `_account_id` (a foreign key to
`stripe.accounts`), `id` generated from `_raw_data`, and one generated column
per top-level field of that spec. Integers are `bigint`, objects and arrays are
`jsonb`, expandable references are the referenced id as `text`, and there are
no enum types. Fields of a newer API version than the spec have no column but
stay in `_raw_data`.

Run against 1.0.32 tables, the 0.48 queries broke in one place and were wrong
in two:

- `billing_subscription_item` compared `subscription_items.price`, now
  `jsonb` (the price id as a JSON string), with a text id. It raised
  `operator does not exist: jsonb = text`, so `status`, `overview`,
  `syncSeats` and `changePlan` failed.
- Rows came back with the whole object twice (`_raw_data` and the columns),
  and without the fields the spec had no column for, such as items'
  `current_period_end` and invoices' `parent` under API versions from
  `2025-03-31`.
- Subscription items that the engine marked `deleted` (both versions do
  this when an item leaves its subscription) were returned with the live
  ones, in 0.48 as well.

`entitlements` reads `customer` and `lookup_key`, which 1.0.32 always adds to
`active_entitlements` (`OPENAPI_COMPATIBILITY_COLUMNS`), so its SQL works
unchanged. 1.0.32 does not fill that table from webhooks, though (step 4
below).

## Decision

Pin `SPEC_PINS.stripeSyncEngine` to `1.0.32`, and make every billing read go
through `stripeRow(alias)` in `src/sql/modules/billing-platform.ts`:
`coalesce(to_jsonb(x) -> '_raw_data', '{}') || (to_jsonb(x) - '_raw_data')`.
On a 1.x row that is the Stripe object with the generated columns over it; on
a 0.48 row, which has no `_raw_data`, it is the row unchanged. The price of an
item is `coalesce(row -> 'price' ->> 'id', row ->> 'price')`, which reads an
id, a JSON string or an expanded price. Reads skip items with `deleted`
true. Status filters compare `status::text`, so 0.48's enum columns match a
text argument. `billing_platform_invoices` falls back to
`parent.subscription_details.subscription` for the invoice's subscription.

The billing module goes to version 6; the upgrade step has no SQL of its own,
since rerunning the module replaces the functions. The standards suite
vendors the 1.0.32 bootstrap migration and lists the `active_entitlements`
compatibility columns, since the release has no file for the object tables.
The local stack keeps its 0.48-shaped stub tables in `supabase/schemas/stripe`;
an integration test swaps in 1.x-shaped tables inside its transaction.

Moving an app's engine from 0.48 to 1.x:

1. Replace `@supabase/stripe-sync-engine` with `@stripe/sync-engine@1.0.32`.
   Its ESM build runs migrations (0.48.5's ESM `runMigrations` fails on
   `__dirname` and only logs it), and it depends on `stripe` 17 itself.
2. Call `runMigrations({ databaseUrl, stripeApiVersion })` with a bare date.
   The first run renames `stripe.migrations` to `_migrations`, sees a
   different initial migration and runs `drop schema stripe cascade`. Every
   synced row goes, and so does every object outside the schema that depends
   on it (views, foreign keys), so recreate those afterwards. `runMigrations`
   reads the OpenAPI spec from GitHub unless `openApiSpecPath` points at a
   local copy. Upstream:
   [stripe/sync-engine#357](https://github.com/stripe/sync-engine/issues/357);
   drop this warning once a release keeps the data of a 0.48 install.
3. Build the client with `await StripeSync.create({ stripeSecretKey,
   stripeWebhookSecret, poolConfig, stripeApiVersion })` instead of `new
   StripeSync(...)`, and call `sync.webhook.processWebhook(body, signature)`.
   `sync.webhook.getSupportedEventTypes()` lists the events for the
   endpoint; the `SUPPORTED_WEBHOOK_EVENTS` export in the type declarations
   is `undefined` at run time
   ([stripe/sync-engine#358](https://github.com/stripe/sync-engine/issues/358);
   switch the docs to the constant once a release exports it).
4. Route `entitlements.active_entitlement_summary.updated` around
   `processWebhook`: 1.0.32 skips it because its object type is not in the
   resource registry, so `stripe.active_entitlements` stays empty and the
   `entitlements` module returns no features. Verify the signature with
   `stripe.webhooks.constructEvent` and call
   `sync.webhook.handleAnyEvent(event, sync.accountId)` for that type, which
   reaches the summary handler. 1.0.32 has no backfill for active
   entitlements either. Upstream:
   [stripe/sync-engine#337](https://github.com/stripe/sync-engine/issues/337)
   ([comment](https://github.com/stripe/sync-engine/issues/337#issuecomment-7308285125)).
   The `dev` rewrite handles the event but may no longer delete entitlements
   that drop out of the summary. Remove the routing once a release stores the
   event through `processWebhook` and still deletes those rows.
5. Backfill everything again with `sync.fullSync()`. 1.0.32 lists
   subscriptions without `status: 'all'`, so the backfill skips canceled ones
   (0.48 passed it); webhooks still record cancellations. Upstream:
   [stripe/sync-engine#336](https://github.com/stripe/sync-engine/issues/336)
   ([comment](https://github.com/stripe/sync-engine/issues/336#issuecomment-7308285610));
   PR #338 fixes only `dev`. Drop this note once a 1.x release lists with
   `status: 'all'`.

## Alternatives considered

- **1.x only.** Reading `_raw_data` alone drops 0.48 support for no gain: the
  merge costs one `jsonb` concatenation per row, and apps upgrade the engine
  on their own schedule because the upgrade wipes the schema.
- **Generated columns only.** They depend on the API version the tables
  were made for, so a read of `current_period_end` or `parent` would work for
  one app and return null for another.
- **Stay on 0.48.5.** It is frozen, stores epoch seconds as `integer` (no
  dates after 2038), fails on `invoice.upcoming` and on a database that
  already has an enum such as `public.subscription_status`, and has no
  Accounts v2 `customer_account`.

## Consequences

- Billing reads return the 1.x metadata columns (`_updated_at`,
  `_last_synced_at`, `_account_id`) and no `_raw_data`.
- 1.0.32 still drops an event whose `created` second equals the row's
  `_last_synced_at`
  ([stripe/sync-engine#268](https://github.com/stripe/sync-engine/issues/268),
  [comment](https://github.com/stripe/sync-engine/issues/268#issuecomment-7308286179)),
  so two subscription events in the same second can leave the older state.
  `revalidateObjectsViaStripeApi` works around it. `dev` compares with `>=`,
  and PRs #279 and #303 are open for 1.x; drop this note once one ships.
- Revisit when the source and destination rewrite on the upstream `dev`
  branch ships, since it writes another table shape.
