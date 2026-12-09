import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const SOMEONE = "00000000-0000-4000-8000-0000000000e1";

// Emergency access needs a subject type that a team can open.
const RECORDS = {
  subjects: {
    patient: {
      table: "public.patients",
      title: "name",
      permissions: { read: "patients.read" },
      team: { actions: ["read", "write"] },
    },
  },
};

const PATIENTS = `create table public.patients (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, name text);`;

const request = (user: string): string =>
  seed(
    "request",
    `insert into ${T}.access_requests (tenant_id, user_id, role, granted_at) values ('${OTHER}', '${user}', 'admin', now())`,
  );

describe("access requests of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["access-requests"],
    setup: request(SOMEONE),
    read: "access_requests.read",
    calls: { request: ["end_access($id)"] },
    forbidden: "42501 ACCESS_REQUEST_FORBIDDEN %",
    holder: true,
  });
});

describe(
  "access requests of another organization, for their requester",
  BOOT,
  () => {
    // The requester sees their own request without access_requests.read, as the
    // select policy decides, and may end their own access.
    foreignRecordTests({
      blocks: ["access-requests"],
      setup: request(READER),
      read: "access_requests.create",
      calls: { request: ["end_access($id)"] },
      admits: new Set(["end_access"]),
      forbidden: "42501 ACCESS_REQUEST_FORBIDDEN %",
    });
  },
);

describe("emergency access of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["access-requests", "subjects"],
    layout: RECORDS,
    prelude: PATIENTS,
    setup: seed(
      "emergency",
      `insert into ${T}.access_requests (tenant_id, user_id, role, emergency, granted_at) values ('${OTHER}', '${SOMEONE}', 'admin', true, now())`,
    ),
    read: "access_requests.read",
    calls: { emergency: ["review_emergency_access($id, 'justified')"] },
    forbidden: "42501 ACCESS_REQUEST_FORBIDDEN %",
    holder: true,
  });
});
