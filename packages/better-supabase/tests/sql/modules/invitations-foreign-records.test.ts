import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  HOLDER,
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

// The catalog model, which the platform suite needs for platform roles. Both
// suites use it, so the file boots one database for them.
const catalog = { modules: { permissions: { model: "catalog" } } } as const;

describe("invitations of another organization", BOOT, () => {
  foreignRecordTests({ blocks: ["invitations"], layout: catalog, ...suite });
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

// An expired platform invitation, with platform roles from the catalog model.
// Its select policy and its edit both need platform.invite, which only the
// holder has here: everyone else must get the missing answer, not the expiry.
describe(
  "platform invitations, for a caller without platform.invite",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["invitations"],
      layout: catalog,
      setup: `  create or replace function better_supabase.platform_can(member uuid, permission text)
  returns boolean language sql stable as $stub$
    select member = '${HOLDER}' and permission = 'platform.invite'
  $stub$;
${seed(
  "invitation",
  `insert into better_supabase.platform_invitations (email, role, token_hash, expires_at) values ('admin@example.com', 'platform_admin', md5('invite-2'), now() - interval '1 day')`,
)}`,
      read: "members.invite",
      calls: { invitation: ["update_invitation($id)"] },
      missing: { update_invitation: "P0002 INVITATION_INVALID %" },
      // No tenant permission reads a platform invitation, so the reader gets the
      // missing answer as well.
      reads: new Set(["update_invitation"]),
      forbidden: "42501 INVITATION_FORBIDDEN %",
      holder: true,
    });
  },
);
