import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
  STORAGE,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const CALLS = [
  "verify_data_subject_request($id, 'signed in')",
  "extend_data_subject_request($id, 'many records')",
  "fulfil_data_subject_request($id)",
  "refuse_data_subject_request($id, 'not the subject')",
  "get_data_subject_request($id)",
  "erase_data_subject($id)",
];

describe("data subject requests of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["data-lifecycle"],
    prelude: STORAGE,
    setup: seed(
      "request",
      `insert into ${T}.data_subject_requests (tenant_id, kind, requester, due_at) values ('${OTHER}', 'erasure', 'someone@example.com', now() + interval '30 days')`,
    ),
    // Requests have no select policy: the export permission is both the read
    // and the handling check, so its holder gets through every call.
    read: "data_lifecycle.export",
    calls: { request: CALLS },
    admits: new Set(CALLS.map((call) => call.slice(0, call.indexOf("(")))),
    forbidden: "42501 DSAR_FORBIDDEN %",
    holder: true,
  });
});
