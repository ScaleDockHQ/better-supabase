import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const NURSE = "00000000-0000-4000-8000-0000000000d1";

const LAYOUT = {
  subjects: {
    patient: {
      table: "public.patients",
      title: "name",
      permissions: { read: "patients.read" },
      team: { actions: ["read", "write"] },
    },
  },
};

const PRELUDE = `create table public.patients (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  name text not null
);`;

// A patient of the other organization with one person on its team.
const setup = (member: string): string =>
  [
    `  insert into auth.users (id) values ('${member}');`,
    seed(
      "patient",
      `insert into public.patients (organization_id, name) values ('${OTHER}', 'Ada')`,
    ),
    seed(
      "member",
      `insert into ${T}.subject_members (tenant_id, subject_type, subject_id, user_id, role) select '${OTHER}', 'patient', $patient::text, '${member}', 'member'`,
    ),
  ].join("\n");

const CALLS = { member: ["end_subject_member($id, current_date + 1)"] };

describe("record team members of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["subjects"],
    layout: LAYOUT,
    prelude: PRELUDE,
    setup: setup(NURSE),
    read: "patients.read",
    calls: CALLS,
    forbidden: "42501 SUBJECT_MEMBER_FORBIDDEN %",
    holder: true,
  });
});

// The member reads their own row, as the read policy allows, so ending it is
// refused rather than missing.
describe(
  "a record team row of another organization, for its member",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["subjects"],
      layout: LAYOUT,
      prelude: PRELUDE,
      setup: setup(READER),
      read: "nothing.read",
      calls: CALLS,
      forbidden: "42501 SUBJECT_MEMBER_FORBIDDEN %",
    });
  },
);
