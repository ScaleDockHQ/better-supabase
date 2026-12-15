# 1393: Turn logged hours into hour types without changing time entries

- Status: accepted
- Date: 2026-12-11
- Summary: Time rules turn logged hours into hour types in reversible runs and never change the time entries

## Context

Shift work pays by hour type: evening, night, Sunday, public holiday and
overtime each carry a surcharge, set by an employment agreement (BS-N22).
`time-entries` logs what people worked and `payroll-export` adds it up, but
nothing splits an entry by the clock or the calendar. Odoo and Personio keep
the logged hours and compute pay types from rules next to them.

## Decision

- A `time-rules` block holds profiles of ordered rules. The first rule whose
  conditions all hold claims a stretch of time, evaluated by the minute in the
  profile's time zone. Conditions are weekdays, a time range, public holiday
  and a weekly threshold. The weekly count leaves breaks out.
- Time entries are never changed. An applied run stores lines; reversing the
  run marks it reversed, and totals count applied runs only, so the raw hours
  are what counts again.
- A dry run is the default. It returns the lines, which rule claimed how many
  minutes, and a diff against the applied lines of the period.
- An applied run may not overlap another applied run, and a period is at
  most 93 days, so a run stays cheap to evaluate.
- `payroll-export` gets a `time-rules` source that replaces `time-entries`.
  Worked lines carry the rule's component, or the hour type, as their code,
  and breaks are not paid. A period without an applied run has no worked
  lines, so the app applies a run first.
- Holidays come from `public-holidays` when it is installed.

## Alternatives considered

- Writing the hour type onto each time entry. It changes the log, so a rule
  change needs a rewrite and a reversal loses history.
- Evaluating the rules inside `payroll-export` on each collection. The
  result could not be previewed or compared with an earlier run.
- Paying the raw entries for time no run covers. It makes a missing run pay
  at the base rate without a trace.

## Consequences

Payroll for a period needs two steps, applying a run and creating the payroll
run, and an unapplied period pays nothing from this source. Rules do not model agreement
specific limits such as maximum daily hours.

The `time-rules` entry in `tests/sql/practices-baseline.json` counts its
security definer functions and row triggers.
