import { describe, expect, it } from "vitest";

import { ocsfClassOf, toOcsf } from "../../src/blocks/audit/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

// OCSF 1.9.0: base attributes every event carries, and the attributes the
// classes exportAuditLog emits require (schema.ocsf.io/1.9.0/classes).
const BASE = [
  "activity_id",
  "category_uid",
  "class_uid",
  "metadata",
  "severity_id",
  "time",
  "type_uid",
] as const;

const CLASS_REQUIRED: Readonly<Record<number, readonly string[]>> = {
  3002: ["user", "service"],
  3004: ["entity"],
  3006: ["group", "user"],
  3007: ["user"],
  3008: ["iam_role"],
  6003: ["actor", "api", "src_endpoint"],
};

const CATEGORY: Readonly<Record<number, number>> = {
  3002: 3,
  3004: 3,
  3006: 3,
  3007: 3,
  3008: 3,
  6003: 6,
};

const ACTIVITIES: Readonly<Record<number, readonly number[]>> = {
  3002: [0, 1, 2, 3, 4, 5, 6, 7, 99],
  3004: [1, 2, 3, 4, 99],
  3006: [1, 2, 3, 4, 5, 6, 7, 8, 99],
  3007: [...Array.from({ length: 19 }, (_, index) => index + 1), 99],
  3008: [...Array.from({ length: 11 }, (_, index) => index + 1), 99],
  6003: [1, 2, 3, 4, 99],
};

const at = Temporal.Instant.from("2026-10-06T12:00:00Z");

const ENTRIES = [
  {
    id: "1",
    occurredAt: at,
    op: "insert",
    table: "public.deals",
    record: "d1",
  },
  {
    id: "2",
    occurredAt: at,
    op: "update",
    table: "public.deals",
    record: "d1",
    changed: ["stage"],
  },
  {
    id: "3",
    occurredAt: at,
    op: "delete",
    table: "public.deals",
    record: "d1",
  },
  {
    id: "4",
    occurredAt: at,
    op: "event",
    eventType: "api_key.created",
    actor: "u1",
  },
  {
    id: "5",
    occurredAt: at,
    op: "event",
    eventType: "report.exported",
    outcome: "success",
  },
  {
    id: "6",
    occurredAt: at,
    op: "event",
    eventType: "deal.renamed",
    outcome: "failure",
  },
  { id: "7", occurredAt: at, op: "event", eventType: "member.removed" },
  {
    id: "8",
    occurredAt: at,
    op: "event",
    eventType: "sso.enforced",
    outcome: "skipped",
  },
  {
    id: "9",
    occurredAt: at,
    op: "event",
    eventType: "user.signed_in",
    actor: "u1",
  },
  {
    id: "10",
    occurredAt: at,
    op: "event",
    eventType: "impersonation.started",
    actor: "admin",
    record: "u2",
  },
  {
    id: "11",
    occurredAt: at,
    op: "event",
    eventType: "organization.member_added",
    record: "u2",
  },
  { id: "12", occurredAt: at, op: "event", eventType: "mfa_factor.enrolled" },
  { id: "13", occurredAt: at, op: "event", eventType: "invitation.created" },
  {
    id: "14",
    occurredAt: at,
    op: "event",
    eventType: "role.permission_added",
    record: "r1",
  },
  { id: "15", occurredAt: at, op: "event", eventType: "team_member.added" },
];

describe("OCSF events from exportAuditLog", () => {
  it(`pins OCSF ${SPEC_PINS.ocsf}`, () => {
    expect(SPEC_PINS.ocsf).toBe("1.9.0");
  });

  it.each(ENTRIES.map((entry) => [entry.id, entry] as const))(
    "entry %s has the base and class attributes",
    (_id, entry) => {
      const event = toOcsf(entry, { name: "Acme", vendor_name: "Acme Inc." });

      for (const attribute of BASE) {
        expect(event).toHaveProperty(attribute);
      }

      const classUid = Number(event["class_uid"]);
      const activity = Number(event["activity_id"]);

      expect(event["category_uid"]).toBe(CATEGORY[classUid]);

      for (const attribute of CLASS_REQUIRED[classUid] ?? []) {
        expect(event).toHaveProperty(attribute);
      }

      expect(ACTIVITIES[classUid]).toContain(activity);
      // type_uid is class_uid * 100 + activity_id.
      expect(event["type_uid"]).toBe(classUid * 100 + activity);
      // 99 (Other) needs its sibling string.
      expect(
        activity !== 99 || typeof event["activity_name"] === "string",
      ).toBe(true);
      expect(
        event["status_id"] !== 99 || typeof event["status"] === "string",
      ).toBe(true);
      expect(event["metadata"]).toMatchObject({
        version: SPEC_PINS.ocsf,
        product: { name: "Acme" },
      });
      expect([0, 1, 2, 3, 4, 5, 6, 99]).toContain(event["severity_id"]);
      expect(Number.isInteger(event["time"])).toBe(true);
      expect(
        classUid !== 6003 ||
          typeof (event["api"] as { operation?: unknown }).operation ===
            "string",
      ).toBe(true);
    },
  );
});

describe("ocsfClassOf", () => {
  it.each([
    ["user.signed_in", 3002, 1],
    ["session.revoked", 3002, 2],
    ["impersonation.started", 3002, 7],
    ["support_session.ended", 3002, 7],
    ["organization.member_added", 3007, 1],
    ["organization.member_removed", 3007, 3],
    ["organization.member_suspended", 3007, 5],
    ["organization.role_changed", 3007, 16],
    ["organization.role_removed", 3007, 17],
    ["api_key.created", 3007, 18],
    ["api_key.rotated", 3007, 18],
    ["api_key.revoked", 3007, 19],
    ["mfa_factor.enrolled", 3007, 12],
    ["mfa.unenrolled", 3007, 13],
    ["invitation.revoked", 3007, 99],
    ["role.created", 3008, 1],
    ["custom_role.deleted", 3008, 3],
    ["role.permission_removed", 3008, 5],
    ["team_member.deleted", 3006, 4],
    ["deal.created", 6003, 1],
    ["sso.enforced", 6003, 99],
  ] as const)(
    "maps %s to class %i, activity %i",
    (type, classUid, activity) => {
      expect(ocsfClassOf(type)).toMatchObject({
        class_uid: classUid,
        activity_id: activity,
      });
    },
  );
});
