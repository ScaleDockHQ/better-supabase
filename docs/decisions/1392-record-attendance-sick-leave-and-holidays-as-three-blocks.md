# 1392: Record attendance, sick leave and public holidays as three blocks

- Status: accepted
- Date: 2026-12-11
- Summary: Attendance, sick leave and public holidays are three blocks, and the older blocks keep their own holiday handling

## Context

Adopters in care, trades and retail need a record of presence, sick leave
that does not mix with vacation balances, and public holidays by region
(BS-N16). `time-entries` logs work against subjects, `shifts` plans it,
`leave` keeps tracked balances, and `calendar`, `leave`, `shifts` and `sla`
each handle holidays in their own way.

## Decision

- Three blocks, each with its own permissions: `public-holidays`
  (calendars and days), `attendance` (clock records and daily summaries) and
  `sick-leave` (cases and their updates). Attendance and sick leave read
  `public_holiday_name` only when `public-holidays` is installed.
- Calendars are tables, seeded from built-in days for 2026 to 2030 and
  editable by hand. A regional calendar holds the national days plus its own;
  differences where a region replaces a national day are edited by hand.
- Attendance is a record, not a timer: one open record per person, a
  correction replaces the times and keeps its reason, and hours are
  derived per day in a time zone.
- Sick leave stores no diagnosis, only a share of work out, dates and a
  logistics note, because health data would bring duties this block should
  not carry.
- `calendar`, `leave`, `shifts` and `sla` are not changed. Moving them to
  the shared calendars is a later change.

## Alternatives considered

- Extending `leave` with a sick type. Balances and approvals do not fit a
  case that starts the day someone calls in.
- One block for all three. Adopters want attendance without sick leave.
- Fetching holidays from a service at run time. It adds a network
  dependency to a read on the decision path.

## Consequences

Two places now know holidays until the older blocks adopt these calendars.
The built-in days stop at 2030 and cover a fixed set of countries.

The practices ratchet gets entries for `public-holidays`, `attendance` and
`sick-leave` in `tests/sql/practices-baseline.json`. The sick leave entry
includes a `percent-column` count of 4, because a share of work out reads
naturally as a percentage in a case file; the columns are integers from 1
to 100 and not rates.
