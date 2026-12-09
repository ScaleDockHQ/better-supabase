import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("document templates of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["document-templates"],
    setup: seed(
      "template",
      `insert into ${T}.document_templates (tenant_id, document_type, body) values ('${OTHER}', 'invoice', 'Hello')`,
    ),
    read: "document_templates.read",
    calls: { template: ["set_document_template_active($id, false)"] },
    forbidden: "42501 DOCUMENT_TEMPLATE_FORBIDDEN %",
    holder: true,
  });
});
