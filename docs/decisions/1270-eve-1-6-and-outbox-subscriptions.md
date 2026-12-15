# 1270: Move to eve 1.6 and relay subscriptions from the outbox

- Status: accepted
- Date: 2026-11-29
- Summary: Move to eve 1.6 and relay channel subscriptions from the outbox

## Context

eve 1.6.0 was published 2026-11-28 17:04 UTC. It bundles the same
`@workflow/core` 5.8.0 and `@workflow/world` 5.4.0 the Supabase World speaks
(ADR 1248), and it promotes dynamic schedules to `eve/schedules`. It also
adds channel subscriptions (`experimental.subscriptions` on `defineChannel`)
and puts `history` parts on `delivery.consumed`. `$eve.stream_version` is now
a run attribute. The World already stores run attributes, so the protocol and
the `workflow-sdk` module do not change.

`trustPolicy: no-downgrade` rejects several catalog pins that shipped without
the provenance their predecessors had. `trustPolicyIgnoreAfter` trusts a
release 30 days after it was published, so each exception is an exact package
and a removal date.

## Decision

Pin `eve` 1.6.0 and raise the peer floor to `>=1.6.0 <2`. `sessionHistory`
returns eve's `SessionHistoryMessage` parts by default (`include: "text"`
keeps the old shape). `syncSession` projects `delivery.consumed` history and
file parts, stores the full `ErrorInfo` on `ai_runs.usage.errorInfo` (the
table has no metadata column), and marks a session `failed` when
`session.ended` carries an error. `capEveParts` enforces eve's 64-part limit
without importing eve.

`supabaseSubscriptions` (`src/eve/subscriptions.ts`) is the Supabase source
for channel subscriptions. It does not import eve. The catalog is the
configured outbox types. `onSubscribe` narrows the scope to the principal's
tenant and can re-check read access. The relay is an outbox consumer named
`eve-subscriptions`: it emits `{ tenant }` and, when the event has a subject,
`{ tenant, subject }`, with the outbox id as the occurrence id.

`@vercel/sandbox` moves to 5.0.0. The peer range stays `>=4.1.0 <6` so eve's
bundled 4.0.0 and the catalog pin both fit. `@supabase/mcp-server-supabase`
moves to 0.21.0. Both keep the methods the structural types call.

The `trustPolicyExclude` entries, and when each one can be removed:

| Package                    | Trusted after        |
| -------------------------- | -------------------- |
| `@vercel/oidc@4.0.9`       | 2026-12-12 15:58 UTC |
| `@vercel/cli-config@0.4.0` | 2026-12-12 16:00 UTC |
| `@vercel/kms@0.3.13`       | 2026-12-25 20:45 UTC |
| `@vercel/connect@2.9.6`    | 2026-12-25 20:47 UTC |
| `@vercel/oidc@5.0.0`       | 2026-12-25 20:49 UTC |
| `@vercel/functions@3.12.0` | 2026-12-27 19:05 UTC |
| `knip@6.49.0`              | 2026-12-27 20:21 UTC |

The `@vercel/kms@0.3.13` entry was removed on 2026-12-06: no `@vercel/kms`
release has ever carried provenance, so `no-downgrade` never rejected it.

## Alternatives considered

Subscribing to library domain events instead of app-table row events. The
outbox already carries the row events the app opted into, and a second event
stream would duplicate the trigger.

Importing `ChannelSubscriptionsDefinition` from eve in the runtime entry.
The entry stays free of an eve import and the type test checks the structural
shape against the real type.

Leaving history as text. eve 1.6 accepts tool and file parts, and a text-only
seed drops them on an upgrade.

## Consequences

`sessionHistory`'s default return value changes from `{ text }` to `{ parts }`.
Callers that read `.text` pass `include: "text"`. Live subscription delivery
on Vercel is still unproven. Remove each trust exception after its date, once
`pnpm install` accepts the release on its own.
