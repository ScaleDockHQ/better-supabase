import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

describe("invite codes of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["waitlist"],
    // The block hashes codes with pgcrypto in the extensions schema.
    prelude: "create schema if not exists extensions;",
    // The code goes straight into its table: the check under test doesn't
    // depend on how it was created.
    setup: seed(
      "code",
      `insert into better_supabase.invite_codes (code_hash, prefix, tenant_id) values ('hash', 'TEAM', '${OTHER}')`,
    ),
    // Only an inviter sees an organization's codes, so the reader holds
    // waitlist.invite and may revoke.
    read: "waitlist.invite",
    calls: { code: ["revoke_invite_code($id)"] },
    returns: new Set(["revoke_invite_code"]),
    admits: new Set(["revoke_invite_code"]),
    forbidden: "42501 WAITLIST_FORBIDDEN %",
    holder: true,
  });
});
