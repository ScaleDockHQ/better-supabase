import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const MEMBER = "00000000-0000-4000-8000-0000000000c1";

// PGlite has no btree_gist, which the block's own assignments table needs for
// its overlap exclusion; the app's copy of that table leaves it out.
const PRELUDE = `create table public.rota_assignments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  shift_id uuid not null,
  user_id uuid not null,
  status text not null default 'assigned',
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  assigned_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (shift_id, user_id)
);`;

const LAYOUT = {
  modules: { shifts: { tables: { assignments: "public.rota_assignments" } } },
  ownTables: { "public.rota_assignments": "app.sql" },
};

// The rows go straight into the tables: the checks under test don't depend on
// how a shift was planned. The shift is published, so shifts.read sees it.
const setup = (member: string): string =>
  [
    seed(
      "template",
      `insert into ${T}.shift_templates (tenant_id, name, starts_time, ends_time) values ('${OTHER}', 'Early', '07:00', '15:00')`,
    ),
    seed(
      "shift",
      `insert into ${T}.shifts (tenant_id, starts_at, ends_at, status) values ('${OTHER}', '2027-03-01 07:00+00', '2027-03-01 15:00+00', 'published')`,
    ),
    seed(
      "assignment",
      `insert into public.rota_assignments (tenant_id, shift_id, user_id, starts_at, ends_at) values ('${OTHER}', $shift, '${member}', '2027-03-01 07:00+00', '2027-03-01 15:00+00')`,
    ),
  ].join("\n");

const ASSIGNMENT_CALLS = [
  "unassign_shift($id, null)",
  "decide_shift_request($id, true)",
  "request_shift_swap($id, gen_random_uuid(), null)",
];

describe("shifts of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["teams", "shifts"],
    layout: LAYOUT,
    prelude: PRELUDE,
    setup: setup(MEMBER),
    read: "shifts.read",
    calls: {
      template: ["archive_shift_template($id)", "restore_shift_template($id)"],
      shift: [
        "cancel_shift($id, null)",
        "assign_shift($id, gen_random_uuid())",
      ],
      assignment: ASSIGNMENT_CALLS,
    },
    forbidden: "42501 SHIFT_FORBIDDEN %",
    holder: true,
  });
});

// The member on an assignment sees it without shifts.read, as the select
// policy says, and may offer it for a swap.
describe("an assignment of another organization, for its member", BOOT, () => {
  foreignRecordTests({
    blocks: ["teams", "shifts"],
    layout: LAYOUT,
    prelude: PRELUDE,
    setup: setup(READER),
    read: "shifts.request",
    calls: { assignment: ASSIGNMENT_CALLS },
    admits: new Set(["request_shift_swap"]),
    forbidden: "42501 SHIFT_FORBIDDEN %",
  });
});
