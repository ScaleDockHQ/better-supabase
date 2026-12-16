import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (modules: readonly string[], layout: Layout = {}): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "forms")
    .map((file) => file.contents)
    .join("\n");

const withLeads = (leads: unknown, handlers?: unknown): Layout => ({
  modules: {
    forms: {
      options: { leads, ...(handlers === undefined ? {} : { handlers }) },
    },
  },
});

const CONTACT = {
  contact: {
    fields: {
      name: "name",
      email: "email",
      phone: "phone",
      company: "company",
      notes: "message",
    },
    region: "NL",
    deal: {
      pipeline: "sales",
      stage: "qualified",
      name: "{company}: website lead",
    },
  },
};

describe("forms leads", () => {
  it("turns a lead form's submission into a person, company, deal, owner and note", () => {
    const sql = sqlOf(
      ["forms", "contacts", "deals", "activities", "assignment", "outbox"],
      withLeads(CONTACT),
    );

    expect(sql).toContain(
      '"form_submission_lead"(submission_id uuid, lead_config jsonb)',
    );
    expect(sql).toContain("when 'contact' then v_link := ");
    expect(sql).toContain('"upsert_person"(v_tenant, null');
    expect(sql).toContain('"upsert_company"(v_tenant, null');
    expect(sql).toContain('"set_company_person"(v_company, v_person');
    expect(sql).toContain('"create_deal"(v_tenant');
    expect(sql).toContain('"assign_subject"(v_tenant');
    expect(sql).toContain('"log_activity"(v_tenant');
    expect(sql).toContain("better_supabase.normalize_phone(");
    expect(sql).toContain("form_submission.converted");
    expect(sql).toContain("before_form_submission_convert");
    expect(sql).toContain("after_form_submission_convert");
    expect(sql).toContain(
      `revoke execute on function "better_supabase"."form_submission_lead"(uuid, jsonb) from public, anon, authenticated;`,
    );
  });

  it("leaves out what isn't installed", () => {
    const sql = sqlOf(["forms", "contacts"], withLeads(CONTACT));

    expect(sql).toContain('"upsert_person"(v_tenant, null');
    expect(sql).not.toContain("create_deal");
    expect(sql).not.toContain("assign_subject");
    expect(sql).not.toContain("log_activity");
  });

  it("renders no lead function without leads", () => {
    expect(sqlOf(["forms"])).not.toContain("form_submission_lead");
  });

  it("keeps a public submission's attribution", () => {
    const sql = sqlOf(["forms", "share-links"]);

    expect(sql).toContain("attribution jsonb default null");
    expect(sql).toContain("'utmSource', 'utmMedium'");
    expect(sql).toContain(`add column "attribution" jsonb`);
  });

  it("checks the activity type against the activities block", () => {
    expect(() =>
      sqlOf(
        ["forms", "contacts", "activities"],
        withLeads({
          contact: { fields: { email: "email" }, activity: "visit" },
        }),
      ),
    ).toThrow(/activity must be one of the activities types/);
    expect(
      sqlOf(
        ["forms", "contacts", "activities"],
        withLeads({ contact: { fields: { email: "email" }, activity: false } }),
      ),
    ).toContain('"form_submission_lead"');
  });

  it("rejects bad lead options", () => {
    expect(() => sqlOf(["forms"], withLeads(CONTACT))).toThrow(
      /needs the contacts block/,
    );
    expect(() => sqlOf(["forms", "contacts"], withLeads("x"))).toThrow(
      /must map form keys/,
    );
    expect(() =>
      sqlOf(["forms", "contacts"], withLeads({ contact: { fields: {} } })),
    ).toThrow(/needs name, givenName, lastName, email or phone/);
    expect(() =>
      sqlOf(
        ["forms", "contacts"],
        withLeads({
          contact: { fields: { email: "email" }, lifecycle: "vip" },
        }),
      ),
    ).toThrow(/lifecycle must be one of/);
    expect(() =>
      sqlOf(
        ["forms", "contacts"],
        withLeads({ contact: { fields: { mail: "email" } } }),
      ),
    ).toThrow(/fields.mail is not an option/);
    expect(() =>
      sqlOf(
        ["forms", "contacts"],
        withLeads(
          { contact: { fields: { email: "email" } } },
          { contact: "public.x" },
        ),
      ),
    ).toThrow(/already has a handler/);
    expect(() =>
      sqlOf(
        ["forms", "contacts"],
        withLeads({
          contact: { fields: { email: "email" }, deal: { closeInDays: -1 } },
        }),
      ),
    ).toThrow(/closeInDays/);
  });
});
