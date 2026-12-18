# 1454: Isolate failing tenants in the outbox consumer and retain emitted keys

- Status: accepted
- Date: 2026-12-17
- Summary: Default `blocks.outbox.options.isolateTenants` to `true`, add dead-letter replay and `keyRetention`, and acknowledge succeeded events in `relay()`.

## Context

A single failing tenant in a shared outbox consumer previously blocked delivery
for every other tenant, and purging old outbox rows allowed duplicate keys to
be re-emitted.

## Decision

Default `isolateTenants` to `true` using `outbox_consumer_tenants` for
per-tenant backoff, add keyset-paged `outbox_dead_letters` and
`outbox_replay_dead_letter`, add `outbox_keys` controlled by
`options.keyRetention`, and update `relay()` to acknowledge through the last
succeeded event before failing the throwing position.

## Alternatives considered

Creating one consumer per tenant was rejected because tenant counts scale into
the thousands and each consumer would need its own cursor.

## Consequences

Delivery order is preserved per tenant rather than globally across tenants when
one tenant fails. Applications that require global ordering across tenants can
set `isolateTenants: false`.
