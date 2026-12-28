# 1468: Scope the Supabase World's run keys to the tenant

- Status: accepted
- Date: 2026-12-28
- Summary: A start key on the Supabase World belongs to the tenant of the start; `workflow_run_keys` is keyed on the tenant and the key

## Context

`startOnce` and `startFor` claim an idempotency key in one of three places: the
run registry, the World's run keys, or an atomic start hook. The registry is
unique per tenant and key (ADR 0209), and the hook token holds the tenant and
the key (ADR 1410). The Supabase World's `workflow.workflow_run_keys` had
`key` as its primary key, and `startKeyed` passed no tenant to the claim or to
the two `runForKey` lookups that follow it. ADR 1410 accepted that and told
callers to put the tenant in the key.

Nothing enforced that. A tenant that started with another tenant's key got a
handle to that tenant's run, or waited five seconds on its claim and failed.
The same call isolated tenants on every World except the default one, and the
docs page did not say so.

## Decision

`workflow.workflow_run_keys` gets a `tenant_id text not null default ''`
column, and its primary key is `(tenant_id, key)`. The value is the
`bsb.tenant` attribute of the start. A start without a tenant stores `''`, so
those starts share one slot per key and stay unique without a nullable key
column.

`workflow_claim_run_key`, `workflow_set_run_key` and
`workflow_release_run_key` take a `tenant` argument (`null` for none).
`WorkflowRunKeys.claim`, `set` and `release` take the tenant as a required
argument, and `runForKey` does too, so a caller can't leave it out by accident.
`startKeyed` and `graphStarter` pass the tenant of the start to every one of
them.

The `workflow-sdk` SQL module moves to version 12. Its step from version 11
adds the column, fills it from the `bsb.tenant` attribute of each key's run,
replaces the primary key and drops the three functions without the `tenant`
argument, because a call that relies on the defaults would match both.

## Alternatives considered

- Keep the global table and prefix the key with the tenant in `startKeyed`.
  The limit of 500 characters would then cover the tenant too, `purge` and
  support queries could not filter by tenant, and a caller of `world.runKeys`
  would still have to know the prefix.
- A nullable `tenant_id` with a `unique nulls not distinct` index. A primary
  key can't hold a null, so the table would lose its primary key, which
  logical replication and doctor's table checks expect.
- Leave it to callers, as ADR 1410 did. The key is the caller's own string on
  every other path, and one forgotten prefix shares a run between tenants.

## Consequences

Two tenants can use the same key on every World. A custom World that
implements `runKeys` has to accept the tenant; the types refuse a call without
it, but an implementation that ignores the argument still compiles, so the
interface comment says what it must do. Keys claimed before the upgrade whose
run is gone from the World keep the `''` tenant and no longer match a tenant's
start, which then starts a new run. This record replaces the last two
sentences of ADR 1410's consequences.
