import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const SOMEONE = "00000000-0000-4000-8000-0000000000e1";

const setup = (requester: string): string =>
  [
    seed(
      "request",
      `insert into ${T}.approval_requests (tenant_id, subject_type, subject_id, action, policy, requested_by) values ('${OTHER}', 'invoice', 'inv-1', 'send', '{"steps":[]}'::jsonb, '${requester}')`,
    ),
    `insert into ${T}.approval_items (request_id, tenant_id, key) select id, '${OTHER}', 'line-1' from public.foreign_ids where kind = 'request';`,
  ].join("\n");

const calls = {
  request: [
    "record_approval_created($id, 'line-1', 'invoice', 'inv-2')",
    `delegate_approval($id, '${SOMEONE}', null)`,
    "cancel_approval($id, null)",
  ],
};

describe("approval requests of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals"],
    setup: setup(SOMEONE),
    read: "approvals.read",
    calls,
    forbidden: "42501 APPROVAL_FORBIDDEN %",
    holder: true,
    // Only an approver of the current step may delegate it.
    unheld: new Set(["delegate_approval"]),
  });
});

// The requester sees their own request without the read key, as the requests
// read policy decides: they may still cancel it and record what it created,
// and delegating answers forbidden, not missing.
describe("an approval request, for its requester", BOOT, () => {
  foreignRecordTests({
    blocks: ["approvals"],
    setup: setup(READER),
    read: "approvals.request",
    calls,
    admits: new Set(["record_approval_created", "cancel_approval"]),
    forbidden: "42501 APPROVAL_FORBIDDEN %",
  });
});
