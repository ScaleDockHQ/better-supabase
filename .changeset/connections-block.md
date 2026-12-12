---
"better-supabase": minor
---

The new `connections` block holds the accounts an organization or a member connected at an external provider, with the token behind a `credential_ref` and a lease so one worker refreshes it, the sync state of each resource (cursor, full resync, health, backoff and a disable after repeated failures) and a map from external ids to local records that reports which items changed. `syncCalendar` with `googleCalendarSource` syncs a Google calendar into the `calendar` block from its sync token, deletes cancelled events and lists everything again when Google answers 410 Gone. The calendar client's `upsert` takes `recurrenceId` and `originalStart` to save an override of a series.
