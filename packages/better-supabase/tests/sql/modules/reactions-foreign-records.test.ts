import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
  STORAGE,
} from "../../fixtures/foreign-records.ts";

describe("custom emoji of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["attachments", "reactions"],
    prelude: STORAGE,
    setup: seed(
      "emoji",
      `insert into better_supabase.custom_emoji (tenant_id, shortcode, url) values ('${OTHER}', 'party', 'https://example.com/party.png')`,
    ),
    read: "reactions.read",
    calls: { emoji: ["delete_custom_emoji($id)"] },
    returns: new Set(["delete_custom_emoji"]),
    forbidden: "42501 REACTION_FORBIDDEN %",
    holder: true,
  });
});
