# 1371: Sync keeps state and retries and leaves the outside system to a provider

- Status: accepted
- Date: 2026-12-11
- Summary: Sync keeps connections, id maps and per-record status with retries in SQL, and leaves each outside system to a provider port

## Context

Apps that bill customers need their invoices, contacts and payments in an
accounting package such as Exact, Twinfield, Yuki or SnelStart. Every connector
needs the same bookkeeping: which connection a record belongs to, which remote id
a local record has, whether the last push worked, when to retry, and what to do
when a provider rate limits or both sides changed a record. `imports` keeps cursor
state per source for inbound data; an outbound sync is its mirror. `outbox` and
`webhooks` deliver events but track no per-record status or id map.

## Decision

A new `sync` block (`src/blocks/sync`, `src/sql/modules/sync.ts`, `sync-work.ts`).

- Tables: `sync_connections` (tenant, provider, name, status, a credential
  reference, scopes, settings, a conflict policy per entity, terms acceptance,
  `blocked_until`), `sync_id_maps` (local id to remote id per entity),
  `sync_states` (one row per connection, entity, local id and direction, with
  status, attempts, claim and lease), plus service-only cursor and webhook key
  tables.
- The secret is never stored: a connection holds a reference into a credential
  provider, user reads return only `hasCredential`, and settings with
  secret-like keys are refused.
- `request_sync` takes a payload hash. The hash that already synced is a no-op,
  so a double event pushes once. `claim_sync_states` leases due records with
  `for update skip locked` and returns an idempotency key of state id and hash.
- Failures have a kind. The SQL module schedules the retry (exponential backoff or
  the provider's delay), a rate limit holds back only its record unless the
  provider says the scope is the connection, and `unauthorized` moves the
  connection to `needs_auth` and gives the attempt back.
- Conflicts follow a per-entity policy (`local_wins`, `remote_wins`,
  `last_write_wins`), or wait for `resolve_sync_state`.
- The TypeScript `SyncProvider` port (`apiVersion: 1`) has `push` and optional
  `pull` and `verifyWebhook`, plus terms and limits. `run`, `pull` and
  `handleWebhook` drive it. No provider is shipped.
- Permissions are `sync.read`, `sync.request` and `sync.manage`; admins hold
  `sync.*`. Claiming, completing and failing are service role only.

## Alternatives considered

- Ship an Exact or Twinfield client. Rejected: each has its own auth, schema and
  partner terms, and the bookkeeping is the shared part.
- Use `outbox` deliveries as the sync. Rejected: they carry events, not the
  current content, and have no id map or conflict handling.
- Retry in TypeScript only. Rejected: the schedule must survive a worker crash,
  so it lives in the row with a lease.

## Consequences

An accounting connector is one provider object and a `load` function. The block
does not run a scheduler: an app calls `due` and `run` from a cron job or a queue
worker. Pull has no lease, so run one pull per connection and stream at a time.
Revisit if connectors need batched pushes or two-way merges.
