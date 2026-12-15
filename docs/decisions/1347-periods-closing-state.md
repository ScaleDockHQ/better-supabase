# 1347: Periods get a closing state that a post-closing permission can still post into

- Status: accepted
- Date: 2026-12-10
- Summary: Periods get a `closing` state that only a `periods.post_closing` holder can still post into

## Context

`periods` stops writes at `locked` and `closed`. A month-end close needs a step
before that: the month has ended, ordinary users must stop posting, and the
accountant still has to book the late items. SAP Business One calls this
"Period Closing" and keeps the authorization to post into it apart from the
authorization to change a period's status.

## Decision

- `PERIOD_STATUSES` gains `closing`, between `open` and `locked`.
- `periods.post_closing` is a new tenant permission. `period_is_open` answers
  false for a closing period unless the caller holds it, or is the service
  role. `locked` and `closed` still answer false for everyone.
- `start_period_closing(period_id)` moves an open period to closing and emits
  `period.close_started`. `start_ended_periods_closing(tenant, as_of, kind)` does it
  for every open period that ended before `as_of`, and returns the moved
  periods. Both need `periods.manage`.
- The automatic move is a function a schedule calls, not a stored setting, so
  the block adds no table and an app picks its own cadence. Running it twice
  moves nothing the second time.
- `lock_period` also takes a closing period, so a lock stops the accountant
  too. `close_period` and `reopen_period` accept a closing period unchanged.
- The audit log and outbox record who moved the period and when.

## Alternatives considered

- A settings table with an "auto closing" flag: it adds state for one
  boolean, and a tenant that wants it can schedule one call.
- Checking the permission inside each writing block: the blocks already ask
  `period_is_open`, so one rule there covers them all.

## Consequences

Callers that read a period's status as an enum see a new value. The
`periods.post_closing` key needs the permission catalog migration, and the
default roles `owner` and `admin` hold it through `periods.*`.
