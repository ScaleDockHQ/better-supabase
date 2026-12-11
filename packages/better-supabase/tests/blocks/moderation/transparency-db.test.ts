import { describe, expect, it } from "vitest";

import type { ModerationStatement } from "../../../src/blocks/moderation/index.ts";

import {
  DSA_STATEMENT_CATEGORIES,
  dsaTransparencyDbStatement,
} from "../../../src/blocks/moderation/index.ts";

/** `statement` without the optional keys named, as a stored row lacks them. */
const without = (
  statement: ModerationStatement,
  ...keys: readonly (keyof ModerationStatement)[]
): ModerationStatement =>
  // SAFETY: deleting optional keys keeps a valid ModerationStatement.
  Object.fromEntries(
    Object.entries(statement).filter(
      ([key]) => !keys.includes(key as keyof ModerationStatement),
    ),
  ) as unknown as ModerationStatement;

const STATEMENT: ModerationStatement = {
  id: "0b7f3c1e-4d4a-4e8e-9f55-1f2e3d4c5b6a",
  organizationId: "org-1",
  itemId: "i1",
  restriction: "account_suspension",
  facts: "Sold counterfeit goods",
  legalGround: "Directive 2004/48/EC",
  automatedDetection: true,
  automatedDecision: false,
  redress: ["internal_complaint"],
  category: "intellectual_property_infringements",
  source: "trusted_flagger",
  territorialScope: ["NL", "de"],
  endsAt: Temporal.Instant.from("2026-11-30T23:30:00Z"),
  createdAt: Temporal.Instant.from("2026-11-01T08:00:00Z"),
};

describe("dsaTransparencyDbStatement", () => {
  it("maps a statement to the Transparency Database fields", () => {
    expect(
      dsaTransparencyDbStatement(STATEMENT, {
        contentType: ["CONTENT_TYPE_PRODUCT"],
        contentDate: Temporal.PlainDate.from("2026-10-30"),
        contentLanguage: "nl",
        accountType: "ACCOUNT_TYPE_BUSINESS",
        sourceIdentity: "Hotline",
      }),
    ).toEqual({
      decision_account: "DECISION_ACCOUNT_SUSPENDED",
      end_date_account_restriction: "2026-11-30",
      decision_facts: "Sold counterfeit goods",
      decision_ground: "DECISION_GROUND_ILLEGAL_CONTENT",
      illegal_content_legal_ground: "Directive 2004/48/EC",
      illegal_content_explanation: "Sold counterfeit goods",
      category: "STATEMENT_CATEGORY_INTELLECTUAL_PROPERTY_INFRINGEMENTS",
      territorial_scope: ["DE", "NL"],
      content_type: ["CONTENT_TYPE_PRODUCT"],
      content_language: "NL",
      content_date: "2026-10-30",
      application_date: "2026-11-01",
      account_type: "ACCOUNT_TYPE_BUSINESS",
      source_type: "SOURCE_TRUSTED_FLAGGER",
      source_identity: "Hotline",
      automated_detection: "Yes",
      automated_decision: "AUTOMATED_DECISION_NOT_AUTOMATED",
      puid: STATEMENT.id,
    });
  });

  it("writes EU out as the member states and maps each decision type", () => {
    const visibility = dsaTransparencyDbStatement({
      ...without(STATEMENT, "legalGround"),
      restriction: "visibility_suspension",
      termsGround: "Terms 4.1",
      source: "own_initiative",
      territorialScope: ["EU", "NL"],
      automatedDecision: true,
    });

    expect(visibility).toMatchObject({
      decision_visibility: ["DECISION_VISIBILITY_OTHER"],
      decision_visibility_other: "Visibility suspended",
      end_date_visibility_restriction: "2026-11-30",
      decision_ground: "DECISION_GROUND_INCOMPATIBLE_CONTENT",
      incompatible_content_ground: "Terms 4.1",
      source_type: "SOURCE_VOLUNTARY",
      automated_decision: "AUTOMATED_DECISION_FULLY",
    });
    expect(visibility.territorial_scope).toHaveLength(27);
    expect(visibility.territorial_scope).toContain("GR");
    expect(
      dsaTransparencyDbStatement(
        { ...STATEMENT, source: "own_initiative" },
        { sourceIdentity: "x" },
      ).source_identity,
    ).toBeUndefined();

    expect(
      dsaTransparencyDbStatement({
        ...STATEMENT,
        restriction: "monetary_suspension",
      }),
    ).toMatchObject({
      decision_monetary: "DECISION_MONETARY_SUSPENSION",
      end_date_monetary_restriction: "2026-11-30",
    });
    expect(
      dsaTransparencyDbStatement({
        ...without(STATEMENT, "endsAt"),
        restriction: "service_termination",
      }),
    ).toMatchObject({
      decision_provision: "DECISION_PROVISION_TOTAL_TERMINATION",
    });
  });

  it("leaves out what a statement from before the DSA columns lacks", () => {
    const old = dsaTransparencyDbStatement({
      ...without(STATEMENT, "category", "source", "endsAt"),
      restriction: "removal",
      territorialScope: [],
    });

    expect(old.category).toBeUndefined();
    expect(old.source_type).toBeUndefined();
    expect(old.decision_visibility).toEqual([
      "DECISION_VISIBILITY_CONTENT_REMOVED",
    ]);
    expect(old.territorial_scope).toHaveLength(27);
    expect(DSA_STATEMENT_CATEGORIES).toHaveLength(16);
  });
});
