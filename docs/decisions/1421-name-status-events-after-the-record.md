# 1421: Name status events after the record

- Status: accepted
- Date: 2026-12-15
- Summary: A state machine records `<record>.status_changed` instead of `status.changed`

## Context

Every event is named `<entity>.<past_verb>`, except those of the state-machine
block: `status.changed`, `status.paused`, `status.resumed` and `status.flagged`
were the same for every machine. A consumer, a webhook or an automation that
wanted only deals had to take every status change and read `subjectType`, and the
event catalog could not say which records an app has.

Some flow steps recorded no event at all: a purchase order that was created or
updated, a changed shift and a changed RFQ.

## Decision

The machine's name, which is its subject type, replaces `status`:
`deal.status_changed`, and `deal.status_paused`, `deal.status_resumed` and
`deal.status_flagged` when the machine has a lifecycle. `better-supabase gen`
writes them as `machineEvents`, typed through `defineMachineEvents`.

Type patterns accept `*.status_changed`, for a consumer that handles every
machine: in `outbox.register`, the timeline and watcher sinks,
`forwardBlockEvents` and `startOnEvent`.

When the block that owns the record already declares `<record>.status_changed`, as
dispatch does for `work_order`, the machine records none. Each change is one
event.

The upgrade step of version 5 renames the event in stored automations, by the
record type each names, and in webhook endpoints, which get the event of every
machine in place of the old one. It does the same for the type patterns of
registered outbox consumers, which the app's code sets again when it registers
them, so the app changes those in code too.

It also renames the stored events that a consumer has yet to pass, and the dead
letters. An app may upgrade with events waiting, and under the old name they
would reach no rule, endpoint or consumer. Events that every consumer passed keep
the name they were sent with. A change that the record's own block recorded too
stays as it is, so that it does not arrive twice.

`purchase_order.created`, `purchase_order.updated`, `shift.updated` and
`rfq.updated` are recorded.

## Alternatives considered

- Both names for one release. Each change would reach a consumer with a pattern
  twice.
- `<record>.<status>`, such as `deal.won`. Statuses are the app's own text and may
  clash with an event the block already records, such as `invoice.paid`.

## Consequences

A handler written for `status.changed` receives nothing until it is renamed; the
changeset lists the names. Delivered outbox rows keep their old name, and
the timeline still recognises them. A workflow definition with a `status.changed`
trigger keeps it until it is saved again.
