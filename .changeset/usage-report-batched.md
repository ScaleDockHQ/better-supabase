---
"better-supabase": minor
---

`reportUsageToStripe` now makes the same few database calls however many tenants have usage. The new `better_supabase.reportable_usage(max_rows, meters, tenants, max_age_days)` reads each tenant's Stripe customer in the database when the `entitlements` module is installed, leaves out counters without a customer or an event name before it applies the batch, and counts them. Events go to Stripe in chunks of 50, and each chunk is marked with one `mark_usage_reported_batch(entries)` call. The new options `eventNames` (a map that also filters the meters), `customers` (one lookup for every tenant) and `maxAgeDays` (default 34, inside Stripe's 35 days) join the result fields `skippedMeters` and `skippedTenants`. The `eventName` and `customer` callbacks still work and are deprecated, and `unreported_usage()` stays until 0.101. Run `better-supabase upgrade` and generate a migration to add the new functions.
