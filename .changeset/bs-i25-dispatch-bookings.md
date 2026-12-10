---
"better-supabase": minor
---

`dispatch` gains bookings: one technician's visit to a work order, with its own status (`scheduled`, `en_route`, `on_site`, `completed`, `cancelled`), a substatus and a `completesWorkOrder` flag. The work order follows its bookings, and `progress(workOrderId)` reads the roll-up. A booking journal (`recordJournal`) keeps working, travel and break time with a billable flag; breaks are billable only with the new `billableBreaks` option. `post(workOrderId)` posts a done work order once into billable time and part lines for billing, with `dispatch.manage` as the back office permission. Run `better-supabase upgrade` and `better-supabase add --adopt` to write the three new tables (`dispatch_bookings`, `dispatch_booking_journals`, `work_order_postings`) and nine functions into a migration. New events: `dispatch_booking.created`, `dispatch_booking.status_changed` and `work_order.posted`.
