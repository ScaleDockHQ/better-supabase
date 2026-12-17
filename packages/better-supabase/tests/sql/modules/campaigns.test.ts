import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const SUBJECTS = {
  contact: {
    table: "public.contacts",
    idType: "uuid",
    deletedAt: "archived_at",
  },
  lead: { table: "public.leads", tenant: false },
};

const sqlOf = (
  options: Record<string, unknown> | undefined,
  modules: readonly string[] = ["campaigns", "outbox"],
): string =>
  renderBlocks(modules, {
    subjects: SUBJECTS,
    modules: { campaigns: { options: options ?? {} } },
    // SAFETY: the subject entries are partial configs the renderer fills in.
  } as never)
    .filter((file) => file.module === "campaigns")
    .map((file) => file.contents)
    .join("\n");

const ADDRESSES = {
  addresses: {
    contact: {
      email: "email",
      sms: "mobile",
      whatsapp: "wa",
      variables: { firstName: "first_name" },
    },
  },
};

describe("campaigns module", () => {
  it("renders the tables, the claim with its checks and the events", () => {
    const sql = sqlOf(ADDRESSES);

    for (const table of [
      "campaigns",
      "campaign_recipients",
      "campaign_suppressions",
      "campaign_conversions",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
    }

    expect(sql).toContain('function "better_supabase"."claim_campaign_batch"(');
    expect(sql).toContain("'suppressed'");
    expect(sql).toContain("for update skip locked");
    expect(sql).toContain("interval '1 minute'");
    expect(sql).toContain('join "public"."contacts" s');
    expect(sql).toContain("campaign_recipient.skipped");
    expect(sql).toContain("campaign_conversion.recorded");
  });

  it("builds one branch per audience subject type with the channel's column", () => {
    const sql = sqlOf(ADDRESSES);

    expect(sql).toContain("when 'email' then");
    expect(sql).toContain('s."mobile"::text');
    expect(sql).toContain('s."wa"::text');
    expect(sql).toContain("jsonb_build_object('firstName', s.\"first_name\")");
    expect(sql).toContain("CAMPAIGN_AUDIENCE_UNKNOWN");
  });

  it("refuses to launch without an audience option", () => {
    const sql = sqlOf(undefined);

    expect(sql).toContain("CAMPAIGN_AUDIENCE_UNKNOWN");
    expect(sql).not.toContain('join "public"."contacts" s');
  });

  it("checks consent only when the consents module is installed", () => {
    expect(sqlOf(ADDRESSES)).not.toContain("consent_missing");
    expect(sqlOf(ADDRESSES, ["campaigns", "outbox", "consents"])).toContain(
      "consent_missing",
    );
  });

  it("waits for an approved launch request only with launchApproval and approvals", () => {
    const gated = sqlOf({ ...ADDRESSES, launchApproval: true }, [
      "campaigns",
      "outbox",
      "approvals",
    ]);

    expect(gated).toContain("CAMPAIGN_APPROVAL_REQUIRED");
    expect(gated).toContain("CAMPAIGN_APPROVAL_STALE");
    expect(gated).toContain('"better_supabase"."open_approval"(');
    expect(gated).toContain("'launch'");

    for (const sql of [
      sqlOf({ ...ADDRESSES, launchApproval: true }),
      sqlOf(ADDRESSES, ["campaigns", "outbox", "approvals"]),
    ]) {
      expect(sql).not.toContain("CAMPAIGN_APPROVAL_REQUIRED");
      expect(sql).toContain("CAMPAIGN_APPROVAL_NOT_REQUIRED");
    }
  });

  it("renders the preview, the test send with its limits and the confirmed count", () => {
    const sql = sqlOf(ADDRESSES);

    expect(sql).toContain('function "better_supabase"."campaign_audience"(');
    expect(sql).toContain(
      'function "better_supabase"."preview_campaign_audience"(',
    );
    expect(sql).toContain(
      'function "better_supabase"."claim_campaign_test_send"(',
    );
    expect(sql).toContain("CAMPAIGN_TEST_RATE_LIMITED");
    expect(sql).toContain("CAMPAIGN_AUDIENCE_CHANGED");
    expect(sql).toContain(
      'create table "better_supabase"."campaign_test_sends"',
    );
    expect(sql).toContain("campaign.test_sent");
  });

  it("rejects a bad audience option", () => {
    expect(() => sqlOf({ addresses: [] })).toThrow(
      /addresses must be an object/,
    );
    expect(() => sqlOf({ addresses: "x" })).toThrow(
      /addresses must be an object/,
    );
    expect(() => sqlOf({ addresses: { company: { email: "email" } } })).toThrow(
      /must be in config.recordTypes/,
    );
    expect(() => sqlOf({ addresses: { lead: { email: "email" } } })).toThrow(
      /with a tenant column/,
    );
    expect(() => sqlOf({ addresses: { contact: "email" } })).toThrow(
      /must be an object/,
    );
    expect(() => sqlOf({ addresses: { contact: [] } })).toThrow(
      /must be an object/,
    );
    expect(() => sqlOf({ addresses: { contact: null } })).toThrow(
      /must be an object/,
    );
    expect(() => sqlOf({ addresses: { contact: {} } })).toThrow(
      /at least one of email, sms, whatsapp/,
    );
    expect(() =>
      sqlOf({ addresses: { contact: { email: "Email;drop" } } }),
    ).toThrow(/must be a column name/);
    expect(() => sqlOf({ addresses: { contact: { email: 5 } } })).toThrow(
      /must be a column name/,
    );
    expect(() =>
      sqlOf({
        addresses: { contact: { email: "email", variables: { "1x": "a" } } },
      }),
    ).toThrow(/is not a field name/);
    expect(() =>
      sqlOf({
        addresses: { contact: { email: "email", variables: { name: "a b" } } },
      }),
    ).toThrow(/must be a column name/);
  });
});
