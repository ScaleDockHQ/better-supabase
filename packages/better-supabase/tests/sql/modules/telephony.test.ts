import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const SUBJECTS = {
  contact: {
    table: "public.contacts",
    idType: "uuid",
    deletedAt: "archived_at",
  },
  deal: { table: "public.deals", idType: "uuid" },
  lead: { table: "public.leads", tenant: false },
};

const sqlOf = (options: Record<string, unknown> | undefined): string =>
  renderBlocks(["telephony", "outbox"], {
    subjects: SUBJECTS,
    modules: { telephony: { options: options ?? {} } },
    // SAFETY: the subject entries are partial configs the renderer fills in.
  } as never)
    .filter((file) => file.module === "telephony")
    .map((file) => file.contents)
    .join("\n");

describe("telephony module", () => {
  it("renders the tables, the one write path and the events", () => {
    const sql = sqlOf({ parties: { contact: { phone: ["mobile", "phone"] } } });

    for (const table of ["phone_numbers", "calls"]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
    }

    expect(sql).toContain('function "better_supabase"."call_upsert"(');
    expect(sql).toContain('function "better_supabase"."record_call"(');
    expect(sql).toContain('s."archived_at" is null');
    expect(sql).toContain('s."mobile"::text');
    expect(sql).toContain('s."phone"::text');
    expect(sql).toContain("call.completed");
    expect(sql).toContain("phone_number.created");
    expect(sql).toContain("!~* '^[a-z][a-z0-9+.-]*://'");
  });

  it("takes one phone column as a string and renders without parties", () => {
    expect(sqlOf({ parties: { contact: { phone: "mobile" } } })).toContain(
      's."mobile"::text',
    );
    expect(sqlOf(undefined)).not.toContain('from "public"."contacts" s');
  });

  it("keeps every row of a subject type without a deletion column", () => {
    const sql = sqlOf({ parties: { deal: { phone: "buyer_phone" } } });

    expect(sql).toContain('from "public"."deals" s');
    expect(sql).not.toContain('s."archived_at" is null');
  });

  it("rejects a bad parties option", () => {
    expect(() => sqlOf({ parties: [] })).toThrow(/parties must be an object/);
    expect(() => sqlOf({ parties: "x" })).toThrow(/parties must be an object/);
    expect(() => sqlOf({ parties: { company: { phone: "p" } } })).toThrow(
      /must be in config.recordTypes/,
    );
    expect(() => sqlOf({ parties: { lead: { phone: "p" } } })).toThrow(
      /with a tenant column/,
    );
    expect(() => sqlOf({ parties: { contact: "p" } })).toThrow(
      /phone must be a column name/,
    );
    expect(() => sqlOf({ parties: { contact: [] } })).toThrow(
      /phone must be a column name/,
    );
    expect(() => sqlOf({ parties: { contact: {} } })).toThrow(
      /phone must be a column name/,
    );
    expect(() => sqlOf({ parties: { contact: { phone: [] } } })).toThrow(
      /phone must be a column name/,
    );
    expect(() => sqlOf({ parties: { contact: { phone: ["a b"] } } })).toThrow(
      /phone must be a column name/,
    );
    expect(() => sqlOf({ parties: { contact: { phone: 5 } } })).toThrow(
      /phone must be a column name/,
    );
  });
});
