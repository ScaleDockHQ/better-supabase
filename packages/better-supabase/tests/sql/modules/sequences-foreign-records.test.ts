import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const records = [
  seed(
    "sequence",
    `insert into ${T}.sequences (tenant_id, key, name) values ('${OTHER}', 'welcome', 'Welcome')`,
  ),
  seed(
    "enrollment",
    `insert into ${T}.enrollments (tenant_id, program, subject_type, subject_id) values ('${OTHER}', 'sequence:' || $sequence::text, 'contact', 'one')`,
  ),
].join("\n");

describe("sequences of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["enrollments", "sequences"],
    setup: records,
    read: "sequences.read",
    calls: {
      sequence: ["delete_sequence($id)"],
      enrollment: ["get_sequence_enrollment($id)"],
    },
    returns: new Set(["delete_sequence"]),
    admits: new Set(["get_sequence_enrollment"]),
    forbidden: "42501 SEQUENCE_FORBIDDEN %",
    holder: true,
  });
});

// A holder of sequences.enroll reads a recipient without sequences.read.
describe(
  "sequence recipients of another organization, for an enroller",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["enrollments", "sequences"],
      setup: records,
      read: "sequences.enroll",
      calls: { enrollment: ["get_sequence_enrollment($id)"] },
      admits: new Set(["get_sequence_enrollment"]),
      forbidden: "42501 SEQUENCE_FORBIDDEN %",
    });
  },
);
