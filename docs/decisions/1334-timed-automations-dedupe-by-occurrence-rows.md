# 1334: Timed automations dedupe by occurrence rows and start at activation

- Status: accepted
- Date: 2026-12-09

## Context

`automations` tested a record only when a trigger event happened. Renewal,
expiry and follow-up reminders ("14 days before the contract ends, email the
owner") fire on a date, not on an event, and every rule engine we compared
(Odoo, Frappe) has them. Those engines keep a repeat guard as a flag on the
record (Frappe's "Set Property After Alert") or as a last-run window (Odoo's
time rules run every 4 hours and act on records due between the last run and
now). A flag column is a change to the subject's table, which better-supabase
never owns, and a last-run window loses records when a run is missed.

## Decision

A rule gains three nullable columns: `timing` (`{ field, offset, unit,
catchUpMinutes? }`), `from_conditions` (a transition's tree over the old
record) and `activated_at`. A new table, `automation_occurrences`, holds one
row per rule, record and due time (the due time as UTC text, so a moved date is
a new occurrence). `run_timed_rule` computes the due time per record in the
caller's time zone, fires a record whose due time is after `activated_at` and
within the catch-up window (one day by default), whose conditions are true now
and that wins the `insert ... on conflict do nothing` on the occurrence row.
Timed rules never match an event, and rules with `from_conditions` need the old
record (`old_subject`).

The database never reads the subject's table: the app passes the records, and
`createTimedRules` (a `block_ticks` handler, `timedRulesTick`) loads them per
rule and dispatches the actions with the occurrence in the action key.
`preview_rule` runs the same code read-only and labels each record `fires`,
`scheduled`, `expired`, `fired`, `no_match` or `no_date`.

Date conditions accept tokens (`today`, `today-3d`, `now+2h`) and the `hour`
and `minute` relative units, resolved in the evaluation's time zone by both
evaluators.

## Alternatives considered

A flag column on the subject, or a `last_run` cursor per rule: the first needs
the subject's table, the second drops records when a run is missed and can't
fire for a record whose date moved. A block schedule in the manifest: the app
must supply the records, so the generated wiring can't call it. A per-record
due table filled by triggers on the subject: it needs a trigger per subject
table and breaks when the date field is nested.

## Consequences

A repeated, overlapping or retried run fires nothing twice, and enabling a rule
fires nothing for dates already past. A job that was down for longer than the
catch-up window skips what came due meanwhile; a rule can raise
`catchUpMinutes`. The scheduler needs an app `records` loader, so a timed rule
works only for subject types the app reads. The tenant's time zone comes from
the app (`timeZone`), as no organization setting holds it. Revisit it if
organizations gain a time zone setting, or if apps want rule firing without a
loader.
