import { describe, expect, it } from "vitest";

import type { Qualification } from "../../../src/blocks/qualifications/index.ts";

import {
  qualificationBadge,
  qualificationFromBadge,
} from "../../../src/blocks/qualifications/index.ts";

const holding: Qualification = {
  id: "q-1",
  organizationId: "org-1",
  qualificationTypeId: "t-1",
  typeKey: "bls",
  typeName: "Basic life support",
  holderType: "member",
  holderId: "u-1",
  grantedOn: Temporal.PlainDate.from("2026-03-01"),
  expiresOn: Temporal.PlainDate.from("2028-03-01"),
  source: "manual",
  status: "valid",
  fields: {},
};

const badgeOptions = {
  issuer: { id: "https://acme.example", name: "Acme" },
  achievement: {
    id: "https://acme.example/badges/bls",
    name: "Basic life support",
    description: "Can give basic life support",
    criteria: "Passed the practical exam",
  },
  recipient: { email: "ada@example.com", hashed: false },
};

describe("qualificationBadge", () => {
  it("writes the holding as an Open Badges 3.0 credential", async () => {
    const credential = await qualificationBadge(holding, badgeOptions);

    expect(credential).toMatchObject({
      id: "urn:uuid:q-1",
      type: ["VerifiableCredential", "OpenBadgeCredential"],
      validFrom: "2026-03-01T00:00:00.000Z",
      validUntil: "2028-03-01T00:00:00.000Z",
      name: "Basic life support",
    });
  });

  it("writes nothing for a revoked holding", async () => {
    expect(
      await qualificationBadge(
        {
          ...holding,
          revokedAt: Temporal.Instant.from("2026-06-01T00:00:00Z"),
        },
        badgeOptions,
      ),
    ).toBeUndefined();
  });
});

describe("qualificationFromBadge", () => {
  const options = {
    types: { "https://acme.example/badges/bls": "bls" },
    holderType: "member" as const,
    holderId: "u-2",
    verified: true,
  };

  it("reads a verified credential as a grant", async () => {
    const credential = await qualificationBadge(holding, badgeOptions);

    expect(qualificationFromBadge(credential, options)).toEqual({
      ok: true,
      input: {
        typeKey: "bls",
        holderType: "member",
        holderId: "u-2",
        grantedOn: Temporal.PlainDate.from("2026-03-01"),
        evidenceNote: "Open Badges credential urn:uuid:q-1 from Acme",
      },
    });
  });

  it.each([
    ["unverified", { verified: false }, {}],
    ["not_open_badge", {}, { type: ["VerifiableCredential"] }],
    ["unknown_achievement", { types: {} }, {}],
    ["invalid_date", {}, { validFrom: "yesterday" }],
    ["expired", {}, { validUntil: "2020-01-01T00:00:00Z" }],
  ])("refuses with %s", async (problem, change, credentialChange) => {
    const credential = await qualificationBadge(holding, badgeOptions);

    expect(
      qualificationFromBadge(
        { ...credential, ...credentialChange },
        { ...options, ...change },
      ),
    ).toEqual({ ok: false, problem });
  });
});
