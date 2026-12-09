import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const MEMBER = "00000000-0000-4000-8000-0000000000c1";

// The rows go straight into the tables: the checks under test don't depend on
// how a request was made.
const setup = (member: string): string =>
  [
    seed(
      "type",
      `insert into ${T}.leave_types (tenant_id, key, name) values ('${OTHER}', 'vacation', 'Vacation')`,
    ),
    seed(
      "request",
      `insert into ${T}.leave_requests (tenant_id, user_id, type_id, starts_on, ends_on, amount) values ('${OTHER}', '${member}', $type, '2027-03-01', '2027-03-03', 3)`,
    ),
  ].join("\n");

const TYPE_CALLS = ["archive_leave_type($id)", "restore_leave_type($id)"];

const REQUEST_CALLS = [
  "cancel_leave_request($id)",
  "update_leave_request($id, null, null, null, null, null)",
  "split_leave_request($id, '2027-03-02', '2027-03-02')",
];

describe("leave of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals", "ledger", "leave"],
    setup: setup(MEMBER),
    read: "leave.read",
    calls: { type: TYPE_CALLS, request: REQUEST_CALLS },
    forbidden: "42501 LEAVE_FORBIDDEN %",
    holder: true,
  });
});

// A member sees the leave types with leave.request and their own requests
// without leave.read, as the select policies say: they may change or cancel
// their request, but only a manager splits approved leave.
describe("leave of another organization, for its requester", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals", "ledger", "leave"],
    setup: setup(READER),
    read: "leave.request",
    calls: { type: TYPE_CALLS, request: REQUEST_CALLS },
    admits: new Set(["cancel_leave_request", "update_leave_request"]),
    forbidden: "42501 LEAVE_FORBIDDEN %",
  });
});
