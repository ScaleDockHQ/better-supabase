import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const MEMBER = "00000000-0000-4000-8000-0000000000d1";

// PGlite has no btree_gist, which the overlap exclusion needs, so entries may
// overlap here.
const LAYOUT = {
  modules: { "time-entries": { options: { overlap: "allow" } } },
};

// The rows go straight into the tables: the checks under test don't depend on
// how an entry was tracked.
const setup = (member: string): string =>
  [
    seed(
      "entry",
      `insert into ${T}.time_entries (tenant_id, user_id, started_at, ended_at) values ('${OTHER}', '${member}', '2027-03-01 09:00+00', '2027-03-01 11:00+00')`,
    ),
    seed(
      "timesheet",
      `insert into ${T}.timesheets (tenant_id, user_id, week) values ('${OTHER}', '${member}', '2027-03-01')`,
    ),
  ].join("\n");

const ENTRY_CALLS = [
  "update_time_entry($id, '{}'::jsonb)",
  "archive_time_entry($id)",
  "restore_time_entry($id)",
  "purge_time_entry($id)",
  "get_time_entry($id)",
];

const TIMESHEET_CALLS = ["reopen_timesheet($id)", "withdraw_timesheet($id)"];

describe("time entries of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals", "time-entries"],
    layout: LAYOUT,
    setup: setup(MEMBER),
    read: "time_entries.read",
    calls: { entry: ENTRY_CALLS, timesheet: TIMESHEET_CALLS },
    returns: new Set(["get_time_entry"]),
    reads: new Set(["get_time_entry"]),
    forbidden: "42501 TIME_FORBIDDEN %",
    holder: true,
  });
});

// A member sees their own entries and weeks without time_entries.read, as the
// select policies say: with track they change their entries and take back
// their week, but only the manage permission reopens it.
describe("time records of another organization, for their member", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals", "time-entries"],
    layout: LAYOUT,
    setup: setup(READER),
    read: "time_entries.track",
    calls: { entry: ENTRY_CALLS, timesheet: TIMESHEET_CALLS },
    returns: new Set(["get_time_entry"]),
    admits: new Set([
      ...ENTRY_CALLS.map((call) => call.slice(0, call.indexOf("("))),
      "withdraw_timesheet",
    ]),
    forbidden: "42501 TIME_FORBIDDEN %",
  });
});
