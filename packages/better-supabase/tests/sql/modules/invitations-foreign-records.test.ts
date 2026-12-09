import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

// An expired open invitation: update_invitation tells its caller it expired,
// which only a caller who can read it may learn. The row goes straight into
// the table: the check under test doesn't depend on how it was sent.
const setup = seed(
  "invitation",
  `insert into better_supabase.invitations (tenant_id, email, role, token_hash, expires_at) values ('${OTHER}', 'new@example.com', 'member', md5('invite-1'), now() - interval '1 day')`,
);

const suite = {
  setup,
  read: "members.invite",
  calls: { invitation: ["update_invitation($id)"] },
  // A missing id gets INVITATION_INVALID. The read key is the invite key, so a
  // reader may edit, and gets INVITATION_EXPIRED.
  missing: { update_invitation: "P0002 INVITATION_INVALID %" },
  reads: new Set(["update_invitation"]),
  forbidden: "42501 INVITATION_FORBIDDEN %",
  holder: true,
} as const;

describe("invitations of another organization", BOOT, () => {
  foreignRecordTests({ blocks: ["invitations"], ...suite });
});

describe("invitations of another organization, with many roles", BOOT, () => {
  foreignRecordTests({
    blocks: ["invitations", "teams"],
    layout: {
      modules: {
        memberships: { options: { roles: { many: true } } },
        invitations: { options: { onAccept: { roles: true, teams: true } } },
      },
    },
    ...suite,
  });
});
