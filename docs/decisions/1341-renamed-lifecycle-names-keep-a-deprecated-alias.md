# 1341: A renamed lifecycle name keeps a deprecated alias for one minor release

- Status: accepted
- Date: 2026-12-10
- Summary: A renamed lifecycle name keeps a deprecated alias, and both events, for one minor release

## Context

ADR 1293 names the hard delete of a record that has an archive `purge`, and
records `<entity>.purged`. Deals, tasks and initiatives kept `delete_deal`,
`delete_task`, `delete_tasks`, `remove_initiative` and the events `deal.deleted`,
`task.deleted` and `initiative.deleted`. A rename of a SQL function or an event
type breaks every caller, webhook subscriber and workflow trigger that names it,
and ADR 1293 left the open item for want of a rule for how to rename.

## Decision

- **SQL.** `purge_deal`, `purge_task`, `purge_tasks` and `purge_initiative` are
  the functions. The old functions stay for one minor release as deprecated
  aliases with the same signature and result. An alias runs the same delete and
  records the new event and the old one, so a subscriber that has not moved
  still hears the delete and one that has moved hears the purge.
- **Events.** `deal.purged`, `task.purged` and `initiative.purged` are the
  events. The old types stay in the event map with a `@deprecated` note and in
  the SQL catalog, so a trigger or a subscription that names one still
  validates. Nothing records the old type except the alias.
- **Client.** `purge` is the method (the set form too, for tasks). `remove`
  stays as a `@deprecated` method that calls the old function. `bulk` takes
  `purge`, and keeps `remove` as its old name. The permission is `purge`, which
  falls back to the key the delete used, so no role changes (ADR 0851).
- **Removal.** The aliases, the old events and the old method go in the next
  minor release after this one. The changeset carries the old-to-new table.
- **Cleanup calls.** A compensating delete inside the library, such as the
  task `create` that removes the row when a custom value is refused, uses
  `purge` and so records only `task.purged`.

The same rule serves the next rename of a function or an event type.

## Alternatives considered

- Rename with no alias. Cleaner, but a webhook subscriber would go silent
  without an error, which is the worst way to break an integration.
- Keep recording only the old event from the alias. It would leave the new
  event unheard by callers that moved halfway.
- Record both events from the new function. It would double every event for
  callers that already moved.

## Consequences

Callers move at their own pace for one release, and the old names are easy to
find by the deprecation tag. For that release an old caller sees two events per
delete. The cost is the extra functions and event types until they are removed;
the guard test in `tests/sql/purge-names.test.ts` keeps a record with an archive
from shipping a `delete_*` without a `purge_*`.
