---
from: "0.114"
to: "0.115"
breaking:
  status-state-machines: "A trigger refuses a status change that the block does not declare."
  outbox-event-keys: "`blocks.<name>.events` writes deterministic event keys."
  outbox-tenant-isolation: "A failing tenant no longer holds back the others in the outbox."
  stock-count-variance: "A stock count includes the movements up to `counted_at`."
  order-payment-cancelled: "A cancelled order payment is `cancelled`, not `canceled`."
  supabase-cli-3-6: "Supabase CLI 3.6.0 is the minimum."
  typegen-0-11: "`@supabase/postgrest-typegen` 0.11.0 and `@supabase/mcp-server-supabase` 0.22.0 are the minimum."
codemods: []
---

# 0.114 to 0.115

## status-state-machines

Sales, purchasing and staff blocks refuse such a move with
`STATE_TRANSITION_INVALID`, a direct update of the column included. Find jobs
and scripts that update a block's status column. Each one follows a declared
move, runs as an import, or names a machine of its own in
`blocks.state-machine.options.machines`. `revert_audit_entries` fails on a
status change no move undoes. The state-machine docs page lists every move.

## outbox-event-keys

A consumer that dedupes on the key has to treat keys from before the upgrade as
opaque strings.

## outbox-tenant-isolation

`blocks.outbox.options.isolateTenants` is `true` by default, so delivery order
holds per tenant. Set it to `false` when a consumer needs one order across
tenants.

## stock-count-variance

Post or close open counts before you apply the migration.

## order-payment-cancelled

`better-supabase upgrade` renames the stored rows. Rename the value where code
compares `payment.status`, and `values.payments.status.canceled` in the config.
`recordPayment` and the provider adapters still take `canceled`. A payments
table of your own keeps its value with
`blocks.orders.values.payments.status: { cancelled: "canceled" }`.

## supabase-cli-3-6

Run `pnpm add -D supabase@3.6.0`. Doctor BS710 reports an older one, and BS717
names the new form of the stack engine setting: `enabled` under
`[experimental.stack]`, and `SUPABASE_EXPERIMENTAL_STACK_ENABLED`.
`db test --json` no longer has `data.slow`.

## typegen-0-11

Run `pnpm add -D @supabase/postgrest-typegen@0.11.0`. If you commit a
snapshot, run `better-supabase gen --save-snapshot` too, because an old one is
refused when it records domains. `ExtrasDomain` has no `baseType` and
`baseSchema`; read `base_type_id` in `generator.types`, or `domain` on a
catalog column. With `supabaseMcp`, run
`pnpm add @supabase/mcp-server-supabase@0.22.0`.
