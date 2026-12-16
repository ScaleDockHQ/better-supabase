# 1412: Webhook authority follows whoever points the endpoint

- Status: accepted
- Date: 2026-12-15
- Summary: Pointing an endpoint makes the caller its owner, and a delivery's payload needs the permission its event was published with

## Context

The webhooks block sends a record or an event only to an endpoint whose owner
(`created_by`) may read it. Members who may update endpoints could change the
URL of an endpoint an admin created, so the admin's read rights decided what
reached a URL the member chose. Members with `webhooks.read` could also select
`webhook_deliveries.payload`, which carries the full record, for tables they
cannot read themselves.

A block's `lockTable` grants `select` on the whole table. When `expose` lists
the table with a column list, the module file that runs after the `grants`
module widened it again.

## Decision

A trigger on the endpoints table, sorted after `bsb_actor`, makes a signed-in
caller who creates the endpoint, changes its URL, event types, record tables
or owner, or turns it back on, its owner. It stamps `owner_changed_at` and
dead-letters the deliveries still queued. `redeliver_webhook` refuses a
delivery created before `owner_changed_at`. The service role keeps the owner it
sets.

`publish_webhook_event` stores the effective read permission in
`webhook_deliveries.read_permission`. Members get `select` on every delivery
column but `payload`, and `get_webhook_delivery` adds `payload` only for a
caller who holds the stored permission. The block adds both columns to an
app's tables that lack them, unless the app maps them to null.

Every module but `grants` drops its grants and revokes on a table `expose`
lists (`withoutExposedGrants` in `src/sql/over-app-tables.ts`).

## Alternatives considered

Refusing URL changes by anyone but the creator breaks teams that share
endpoints. Checking the creator's rights at send time still lets a member
redirect the creator's data. A select policy cannot hide one column, so the
payload stays out of the column grant instead.

## Consequences

A member who edits an endpoint's target loses the old owner's events and
queue, by design. Adopters store `read_permission` in their own triggers that
queue deliveries and leave `payload` out of the deliveries table's `expose`
entry.
