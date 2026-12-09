import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// Version checkpoints need the versions block.
describe("documents of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["versions", "documents"],
    setup: seed(
      "document",
      `insert into ${T}.documents (tenant_id, subject_type, subject_id) values ('${OTHER}', 'note', 'n-1')`,
    ),
    read: "documents.read",
    calls: {
      document: [
        "push_document_update($id, 'AQID')",
        "compact_document($id, 'AQID', 0)",
        "upsert_document_version($id, 'AQID', 'Draft')",
      ],
    },
    forbidden: "42501 DOCUMENT_FORBIDDEN %",
    holder: true,
  });
});
