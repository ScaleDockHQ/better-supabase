# 1355: Dispatch bookings drive the work order and post it once

- Status: accepted
- Date: 2026-12-10
- Summary: Dispatch bookings drive the work order's status and a done work order posts once, with a journal for billable time

## Context

A `dispatch` work order held one technician, one slot and one status, so a job
that takes two visits or two technicians could not be planned, timed or billed
as it happened. Dynamics 365 Field Service keeps the work order apart from its
bookings, derives the work order's status from them, computes time and cost
from a booking journal and ends in a Posted step that creates the invoice
lines. BS-I25 asks for the same in bsb, as the base for a consuming app's
adoption of `dispatch`.

## Decision

- Three tables join the `dispatch` module: `dispatch_bookings` (a technician's
  visit, with its own status `scheduled`, `en_route`, `on_site`, `completed` or
  `cancelled`, a free `substatus` and `completes_work_order`),
  `dispatch_booking_journals` (`working`, `travel` or `break` time with a
  `billable` flag) and `work_order_postings` (one row per work order, unique).
  The existing work order tables and functions keep their shape.
- After every booking change the database brings the work order in line. The
  mapping is `workOrderProgress` in `blocks/dispatch/booking-statuses.ts`:
  completed with the flag, or every live booking completed, is `done` (the other
  live bookings are cancelled); an en route or on site booking sets that
  status; one completed and one scheduled booking reads `in_progress`, which
  the work order keeps as `scheduled` in the next slot; no live booking sends it
  back to `unscheduled`. The work order's technician and slot show the booking
  that matters now, so the board, routes and replanner work unchanged.
- The work order status enum does not gain `in_progress` or `posted`. The
  roll-up is read with `get_work_order_progress`, and posting is the row in
  `work_order_postings`. This keeps existing check constraints, events and
  clients valid.
- A booking's slot may not overlap another live booking of the technician,
  under the advisory lock the work order slots use.
- Working and travel journal time is billable by default. A break is billable
  only when `blocks.dispatch.options.billableBreaks` is on and the entry says
  so. The price list belongs to billing, which `dispatch` does not depend on, so
  the option stands in for it.
- `post_work_order` needs `dispatch.manage` (the back office); the technician
  completes with `dispatch.work`. It needs a `done` work order without live
  bookings, writes one posting whose `lines` are the billable time per
  technician and kind plus the parts, and records `work_order.posted`. A second
  call returns the posting and writes nothing. A posted work order takes no
  more bookings, journal entries or parts (`DISPATCH_POSTED`).

## Alternatives considered

- Add `in_progress` and `posted` to the work order status. It changes a check
  constraint, two events and every client switch for a state the roll-up and
  the posting row already carry.
- Write invoice lines and a time entry from `post_work_order` when `invoices`
  or `time-entries` are installed. It couples `dispatch` to two blocks whose
  line and entry rules change on their own schedule. The posting carries the
  lines and an event, and billing takes them from there. Opening this up later
  is additive.
- A tenant-defined substatus table. A free `substatus` covers the label; a
  validated list can follow when a tenant asks for it.

## Consequences

Multi-visit and multi-technician work orders can be planned, timed and posted
once. A work order uses either its own `schedule` and `setStatus` or bookings,
not both, which the docs say. The invoice and time entry step, tenant
substatus lists and a travel charge rule remain to be built on the posting.
