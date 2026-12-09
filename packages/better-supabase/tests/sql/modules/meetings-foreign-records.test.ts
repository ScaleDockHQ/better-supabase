import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const records = (attendee?: string): string =>
  [
    seed(
      "meeting",
      `insert into ${T}.meetings (tenant_id, kind, title, starts_at) values ('${OTHER}', 'board', 'Board', '2027-03-01 09:00+00')`,
    ),
    seed(
      "agenda",
      `insert into ${T}.meeting_agenda_items (tenant_id, meeting_id, ordinal, title) values ('${OTHER}', $meeting, 1, 'Budget')`,
    ),
    seed(
      "decision",
      `insert into ${T}.meeting_decisions (tenant_id, meeting_id, title) values ('${OTHER}', $meeting, 'Approve the budget')`,
    ),
    ...(attendee === undefined
      ? []
      : [
          `  insert into ${T}.meeting_attendees (meeting_id, tenant_id, user_id) select id, '${OTHER}', '${attendee}' from public.foreign_ids where kind = 'meeting';`,
        ]),
  ].join("\n");

const calls = {
  agenda: ["delete_meeting_agenda_item($id)"],
  decision: ["decide_meeting_decision($id, 'passed')"],
};

describe("meeting records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["meetings"],
    setup: records(),
    read: "meetings.read",
    calls,
    forbidden: "42501 MEETING_FORBIDDEN %",
    holder: true,
  });
});

// An attendee sees the meeting's agenda and decisions without meetings.read,
// as the select policies decide, so changing them answers forbidden.
describe(
  "meeting records of another organization, for an attendee",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["meetings"],
      setup: records(READER),
      read: "meetings.none",
      calls,
      forbidden: "42501 MEETING_FORBIDDEN %",
    });
  },
);
