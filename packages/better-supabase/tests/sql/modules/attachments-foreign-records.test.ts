import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
  STORAGE,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// A record an import registered before its file arrived.
const pending = seed(
  "attachment",
  `insert into ${T}.attachments (tenant_id, name, mime_type, size) values ('${OTHER}', 'scan.pdf', 'application/pdf', 10)`,
);

describe("attachments of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["attachments"],
    prelude: STORAGE,
    setup: pending,
    read: "attachments.read",
    calls: {
      attachment: [
        "claim_attachment_upload($id)",
        "mark_attachment_missing($id)",
      ],
    },
    forbidden: "42501 ATTACHMENT_FORBIDDEN %",
    holder: true,
  });
});

// A member who may upload claims the upload without the read permission, as
// before; an outsider still gets the missing answer.
describe("an attachment upload for its uploader", BOOT, () => {
  foreignRecordTests({
    blocks: ["attachments"],
    prelude: STORAGE,
    setup: pending,
    read: "attachments.upload",
    calls: { attachment: ["claim_attachment_upload($id)"] },
    admits: new Set(["claim_attachment_upload"]),
    forbidden: "42501 ATTACHMENT_FORBIDDEN %",
  });
});
