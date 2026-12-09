import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// PGlite has no pg_jsonschema, whose create statement the fixture drops: this
// stands in for the one function the blocks call. No call here checks answers.
const JSONSCHEMA = `create schema if not exists extensions;
create function extensions.jsonschema_validation_errors(schema json, instance json)
returns text[] language sql immutable as $$ select '{}'::text[] $$;`;

// The rows go straight into the tables: the checks under test don't depend on
// how an inspection was scheduled.
const SETUP = [
  seed(
    "program",
    `insert into ${T}.inspection_programs (tenant_id, name, period_start, period_end) values ('${OTHER}', 'Audits 2027', '2027-01-01', '2027-12-31')`,
  ),
  seed(
    "inspection",
    `insert into ${T}.inspections (tenant_id, number, sequence, kind, title) values ('${OTHER}', 'INS-1', 1, 'internal_audit', 'Warehouse audit')`,
  ),
  seed(
    "finding",
    `insert into ${T}.inspection_findings (tenant_id, inspection_id, number, type, title) values ('${OTHER}', $inspection, 1, 'observation', 'Blocked exit')`,
  ),
].join("\n");

const INSPECTION_CALLS = [
  `update_inspection($id, '{"title": "Renamed"}'::jsonb)`,
  `set_inspection_members($id, '[]'::jsonb)`,
  "start_inspection($id)",
  `upsert_inspection_checklist($id, '{}'::jsonb)`,
  "complete_inspection($id)",
  "close_inspection($id)",
  "create_inspection_finding($id, 'observation', 'Wet floor')",
];

describe("inspections of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["forms", "cases", "inspections"],
    prelude: JSONSCHEMA,
    setup: SETUP,
    read: "inspections.read",
    calls: {
      program: [
        "approve_inspection_program($id)",
        "close_inspection_program($id)",
      ],
      inspection: [...INSPECTION_CALLS, "cancel_inspection($id)"],
      finding: [
        `update_inspection_finding($id, '{"title": "Renamed"}'::jsonb)`,
        "raise_inspection_finding_case($id)",
        "delete_inspection_finding($id)",
      ],
    },
    forbidden: "42501 INSPECTION_FORBIDDEN %",
    holder: true,
  });
});

// A member of an inspection sees it without inspections.read, as the select
// policy says, and its lead with inspections.write may change it.
describe("an inspection of another organization, for its lead", BOOT, () => {
  foreignRecordTests({
    blocks: ["forms", "cases", "inspections"],
    prelude: JSONSCHEMA,
    setup: `${SETUP}
  insert into ${T}.inspection_members (inspection_id, tenant_id, user_id, role)
  select id, '${OTHER}', '${READER}', 'lead' from public.foreign_ids where kind = 'inspection';`,
    read: "inspections.write",
    calls: {
      inspection: [...INSPECTION_CALLS, "cancel_inspection($id)"],
      finding: [
        `update_inspection_finding($id, '{"title": "Renamed"}'::jsonb)`,
      ],
    },
    admits: new Set([
      ...INSPECTION_CALLS.map((call) => call.slice(0, call.indexOf("("))),
      "update_inspection_finding",
    ]),
    forbidden: "42501 INSPECTION_FORBIDDEN %",
  });
});
