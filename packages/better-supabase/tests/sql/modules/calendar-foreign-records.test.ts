import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const ITEM = `'{"title": "Planning", "startsAt": "2027-03-01 09:00+00", "endsAt": "2027-03-01 10:00+00"}'::jsonb`;
const LATER = `'{"title": "Planning", "startsAt": "2027-03-15 09:00+00", "endsAt": "2027-03-15 10:00+00"}'::jsonb`;

const records = (attendee: string): string =>
  [
    seed(
      "calendar",
      `insert into ${T}.calendars (tenant_id, name) values ('${OTHER}', 'Team')`,
    ),
    seed(
      "event",
      `insert into ${T}.calendar_events (tenant_id, calendar_id, uid, starts_at, ends_at, rrule) values ('${OTHER}', $calendar, 'weekly', '2027-03-01 09:00+00', '2027-03-01 10:00+00', 'FREQ=WEEKLY')`,
    ),
    seed(
      "attendee",
      `insert into ${T}.calendar_attendees (tenant_id, event_id, email, user_id) values ('${OTHER}', $event, 'a@example.com', ${attendee})`,
    ),
  ].join("\n");

describe("calendars and events of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["calendar"],
    setup: records("null"),
    read: "calendar.read",
    calls: {
      calendar: ["delete_calendar($id)", `upsert_calendar_event($id, ${ITEM})`],
      event: [
        "purge_calendar_event($id)",
        "cancel_calendar_occurrence($id, '2027-03-08 09:00+00')",
        `split_calendar_event($id, '2027-03-15 09:00+00', 'FREQ=WEEKLY;UNTIL=20270314T000000Z', ${LATER})`,
        "set_calendar_attendee($id, 'b@example.com', 'B', null, 'required')",
        "delete_calendar_attendee($id, 'a@example.com')",
      ],
    },
    forbidden: "42501 CALENDAR_FORBIDDEN %",
    holder: true,
  });
});

// An attendee sees their own attendee row without calendar.read, as the
// attendees select policy decides, so removing it answers forbidden.
describe(
  "an attendee row of another organization, for its attendee",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["calendar"],
      layout: { modules: { calendar: { options: { attendeeKey: "any" } } } },
      setup: records(`'${READER}'`),
      read: "calendar.none",
      calls: { attendee: ["delete_calendar_attendee($id)"] },
      forbidden: "42501 CALENDAR_FORBIDDEN %",
      holder: true,
    });
  },
);
