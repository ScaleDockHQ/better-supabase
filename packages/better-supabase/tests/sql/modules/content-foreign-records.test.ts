import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("content entries of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["content"],
    setup: seed(
      "entry",
      `insert into ${T}.content_entries (tenant_id, type, locale, slug, title) values ('${OTHER}', 'page', 'en', 'about', 'About')`,
    ),
    read: "content.read",
    calls: {
      entry: [
        "update_content_entry($id, '{}'::jsonb)",
        "archive_content_entry($id)",
        "restore_content_entry($id)",
        "publish_content_entry($id)",
        "schedule_content_entry($id, now() + interval '1 day')",
      ],
    },
    forbidden: "42501 CONTENT_FORBIDDEN %",
    holder: true,
  });
});
