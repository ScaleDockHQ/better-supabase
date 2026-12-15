# 1320: Renew the start lease while the engine start runs

- Status: accepted
- Date: 2026-12-08
- Summary: `startOnce` renews its dispatch lease while the engine start runs, and a start that takes over a reserved key looks its run up in the World first

## Context

ADR 0209 made `startOnce` with a `registry` claim a queued run with a
60-second `dispatch_until` lease before it starts the engine run. Eight
concurrent starts of one key started one run on the local stack, but a start
whose engine call took longer than the lease did not: a second start that came
in after the lease ran out claimed the row again and started a second run
(`tests/integration/workflow-start-once.integration.test.ts`, 2 runs before
this change). A starter that died after the engine created its run, but before
`set_workflow_run_engine` recorded it, had the same result one lease later.

## Decision

The `workflows` module gains `renew_workflow_run_dispatch(run, lease)`, which
extends a lease that has not run out yet, and the client gains
`runs.renewDispatch`. While the engine start runs, `startOnce` renews its lease
every third of the lease, so a slow start keeps the key for as long as its
process lives. `StartOnceOptions.lease` sets the lease in seconds (default 60).
A start that claims a row another start reserved first looks the key up in the
World (`runForKey`, through `analytics`) and records the run it finds instead
of starting one. `StartOnceRegistry` takes `renewDispatch` as optional, so a
registry without it keeps the old behavior.

## Alternatives considered

- A start hook token derived from the key, which the SDK admits atomically.
  Every run would carry a hook nothing waits on, and it needs a World with
  atomic start hooks.
- A longer fixed lease. It trades the double start for a key that stays blocked
  for the whole lease after a crash.
- A fencing column on `workflow_runs`. The engine start cannot be cancelled, so
  a fence only tells the losing starter that it lost after its run exists.

## Consequences

A start slower than its lease no longer starts a second run, as long as the
starting process keeps running. A process that stops for longer than two thirds
of the lease while its engine call is in flight can still lose the lease; the
World lookup then finds the run only when the World lists it by its `bsb.key`
attribute. Revisit this record if the SDK gains an idempotent start keyed by
something other than a hook token.
