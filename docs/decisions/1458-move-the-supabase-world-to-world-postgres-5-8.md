# 1458: Move the Supabase World to world-postgres 5.8 and eve 1.18

- Status: accepted
- Date: 2026-12-18
- Summary: World set to workflow 5.13, `@workflow/world` 5.5.1, world-postgres 5.8.0, eve 1.18.0; module version 11; locks stay off

## Context

The World set was held at workflow 5.8, `@workflow/world` 5.4 and
world-postgres 5.5 (ADR 1248), and eve at 1.16. That was the newest eve whose
bundled core runs at most Workflow spec 10, the newest the 5.4 World line
knows. Moving the set needed:

- trust exceptions for the Vercel packages `@workflow/cli` and
  `@workflow/world-vercel` pin;
- the World DDL regenerated with migrations 0034 to 0037;
- a decision on the capabilities world-postgres 5.8 turns on.

The maintainer approved the Vercel exceptions on 2026-12-18.

world-postgres 5.8 adds:

- `app_prefix`, two retention indexes and `workflow_swept_runs` (0035);
- `workflow_events.consumed_through` (0036);
- `workflow_lock_keys` and `workflow_lock_calls` (0037).

It declares `consumedThrough` and `locks` and mints spec 11 runs. 0034 converts
the invocation and snapshot timestamps only on databases first set up by
world-postgres 4.4.

## Decision

Pin workflow 5.13.0, `@workflow/world` 5.5.1, world-postgres 5.8.0,
world-testing 5.1.17, `@workflow/vitest` 5.0.26 and eve 1.18.0. Raise the peer
floors to the same versions: `@workflow/world` `>=5.5.1 <5.6`, world-postgres
`>=5.8.0 <5.9`, workflow `>=5.13.0 <6` and eve `>=1.18.0 <2`.
`WORKFLOW_WORLD_PROTOCOL` and the `workflow-sdk/world` manifest move to 5.5.1.

The World's DDL is regenerated from 5.8.0, and the `workflow-sdk` module goes
to version 11. Its `if not exists` DDL adds the new columns, indexes and tables,
and closes the new tables to the API roles. No upgrade step is needed: the
module's DDL has always created the 0034 columns as `timestamp with time zone`.
The repo stack gets `20270127010025_workflow_world_5_8.sql`, its indexes (built
concurrently in `20270127010026`) and the module data migration that
`add --adopt` writes.

The three new tables are the Workflow SDK's shape (ADR 0098), so the repo's
rules take them as they are. They have no `created_at`, which raises the
module's `table-without-created-at` count in `practices-baseline.json` from 3
to 6 (ADR 1399). `workflow_lock_calls.fencing_token` is the lock's version
number, a `bigint`, not a credential, so the credential column check allows it
as it allows the hook tokens.

The World keeps minting spec 8 runs (ADR 1106). Its pgmq queue takes no run
delivery lease, so it declares no `inBandFence`. Rate limits, locks and
`consumedThrough` are fenced in-band writes, so `createSupabaseWorld` sets
`consumedThrough`, `batchOutcomeBarrier`, `locks` and `lockTicks` to `false`
next to `rateLimits`. `experimental_lock()` and `experimental_rateLimit()` stay
unavailable on the Supabase World.

eve 1.18's `ScheduleProvider` gains optional `getPayload` and
`validateExpression`; `queueScheduleProvider` implements both.

The Vercel functions, connect and firewall pins move to 4.0.3, 3.0.3 and 2.0.2,
and their peer floors to the same versions. ADR 1291 lists each trust
exception.

## Alternatives considered

- Keep eve at 1.16 and the World set at 5.4. This blocks eve's fixes since 1.16
  and every later world-postgres, and the gap grows with each release.
- Declare `locks` and `inBandFence`. That would need a run delivery lease on the
  pgmq queue, which is a new delivery design, not a version move.
- Leave world-postgres's capabilities on. Core would then create spec 11 runs
  whose lock writes the World can't fence, so two deliveries of one run could
  both take a lock slot.

## Consequences

- eve and Workflow apps get the newest releases.
- An app that calls `experimental_lock()` gets the runtime's "unsupported"
  error on this World, as it already does for `experimental_rateLimit()`.
- The tables 0035 and 0037 add stay empty, because the World's own purge
  (`workflow_purge_runs`) handles retention and no tombstones are written.
- Revisit when the queue gains a per-run delivery lease. That would let the
  World declare `inBandFence` and spec 11 together.
