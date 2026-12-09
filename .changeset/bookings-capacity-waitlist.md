---
"better-supabase": minor
---

`bookings` books parties, combines linked resources, applies a policy per service and keeps a waitlist.

- A booking takes `partySize` seats (default 1, at most the service's new `maxParty`). `hold`, `book`, `availableSlots` and the `public` methods take `partySize`. Every seat a live booking holds has a row in `booking_seats`, under an exclusion constraint of its own next to the one on `bookings`.
- `linkResources` links resources that combine: when a resource can't seat a party, the free seats of its linked resources that are open then join in, and the slot lists them in `combinedResourceIds`.
- A service's `horizon` stops slots that far ahead.
- `savePolicy` and `policy` set and read a service's policy: `confirmation` (`auto` or `manual`), `autoConfirmPercent`, `depositAmount` and `currency`, `unpaidHoldFor` (1 to 72 hours), `cancelWindow` with `lateCancel` (`refuse` or `fee`) and `lateCancelFee`, `noShowFee`, and the waitlist's `waitlist`, `offerFor` and `waitlistLock`. A service without a policy behaves as before. A hold that waits for a deposit, approval or a waitlist claim has `awaiting` set, and only a manager confirms it (`BOOKING_DEPOSIT_DUE`, `BOOKING_APPROVAL_REQUIRED`, `BOOKING_OFFER_UNCLAIMED`). A late customer cancel is refused with `BOOKING_CANCEL_TOO_LATE` or adds the fee.
- Deposits and fees are rows in `booking_charges` with `booking.charge_added`, `booking.charge_paid` and `booking.charge_waived` events; the app charges them and calls `settleCharge`. `markNoShow` records `booking.no_show_recorded` and the no-show fee.
- `waitlist.join`, `leave`, `list`, `issueToken` and `claim`, and `public.joinWaitlist`: a freed seat (an expired hold or a cancel) is offered to the first waiting entry whose party fits, as a hold that lasts `offerFor`, and a single-use token claims it. The entries record `booking_waitlist_entry.*` events.

`booking_slots`, `available_slots`, `hold_booking`, `place_booking`, `public_available_slots` and `public_hold_booking` gain a trailing `party` argument with a default, and their old overloads are dropped. `BookingSlot` gains `combinedResourceIds`, and `Booking` gains `partySize`. A booking of more than one seat can't be rescheduled (`BOOKING_PARTY_UNMOVABLE`).
