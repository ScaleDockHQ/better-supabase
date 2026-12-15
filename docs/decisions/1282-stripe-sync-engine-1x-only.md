# 1282: Read Stripe Sync Engine 1.x tables only

- Status: accepted
- Date: 2026-12-06
- Summary: Read Stripe Sync Engine 1.x tables only; 0.48 support is removed

## Context

ADR 1272 moved the `billing` and `entitlements` modules to Stripe Sync Engine
1.0.32 (`@stripe/sync-engine`) and kept reading the tables of 0.48.5
(`@supabase/stripe-sync-engine`). Every billing read went through
`stripeRow(alias)`, which merged `_raw_data` only when a row had it; status
filters compared `status::text` for 0.48's enum columns; and
`billing_platform_invoices` fell back from 0.48's `updated_at` to 1.x's
`_updated_at`. The local stack kept 0.48-shaped stub tables in
`supabase/schemas/stripe`, and the integration suite swapped in 1.x tables
inside a transaction.

0.48 is frozen, and the 0.95 release allows breaking changes. Apps that use the
billing block are moving to 1.x, so carrying two table
shapes costs every read a fallback and every test a second fixture for no app
that stays on 0.48.

## Decision

better-supabase reads Stripe Sync Engine 1.x tables only; 0.48 support is
removed.

- `stripeRow(alias)` in `src/sql/modules/billing-platform.ts` is
  `alias._raw_data || (to_jsonb(alias.*) - '_raw_data')`: the Stripe object
  with the generated columns and the sync metadata over it. It no longer
  falls back to a row without `_raw_data`.
- Status filters compare `status` (`text` in 1.x) without a cast, and
  `billing_platform_invoices().updated_at` is the row's `_updated_at`.
- `supabase/schemas/stripe` holds 1.x-shaped stub tables (`_raw_data`, the
  sync metadata, and a generated column per field the block reads), and the
  integration suites create 1.x tables only.
- `SPEC_PINS.stripeSyncEngine` stays `1.0.32`. The item price read
  (`price.id` or `price`) and the `deleted` item filter stay, since 1.x needs
  both.

A project on 0.48 upgrades the engine to 1.x before it upgrades
better-supabase, following the steps in ADR 1272 and on the billing docs page
(install `@stripe/sync-engine`, run `runMigrations` with a bare
`stripeApiVersion`, recreate what depended on the `stripe` schema, route the
active entitlement summary event, and backfill with `sync.fullSync()`). The
billing module's SQL now names `_raw_data`, so on 0.48 tables its SQL
functions fail to create and its dynamic reads fail with `column
"_raw_data" does not exist`.

## Alternatives considered

- **Keep reading both shapes (ADR 1272).** The merge was cheap, but every
  read, test and stub carried the 0.48 shape for a frozen engine no
  consumer keeps.
- **Read `_raw_data` alone.** The generated columns normalize expandable
  references to ids and carry the sync metadata, so the merge stays.

## Consequences

- Billing reads are one shape, and the stubs match what the engine writes.
- A 0.48 project cannot upgrade better-supabase until it moves the engine,
  and that move wipes the `stripe` schema
  ([stripe/sync-engine#357](https://github.com/stripe/sync-engine/issues/357)).
- The upstream notes in ADR 1272 (#336, #337, #358, #268) still apply.
- Revisit when the rewrite on the upstream `dev` branch ships, since it
  writes another table shape.
