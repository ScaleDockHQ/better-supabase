import { describe, expect, it } from "vitest";

import { createWarranty } from "../../src/blocks/warranty/warranty.ts";

function transport(results: Record<string, unknown>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push({ fn, args });

      return Promise.resolve(results[fn]);
    },
  };
}

const claim = {
  id: "c1",
  organizationId: "org-1",
  title: "Broken seal",
  assetId: "a1",
  amount: "1000",
  currency: "EUR",
  status: "approved",
  supplierId: "s1",
  manufacturer: "Acme",
  decision: "wear",
  decidedAt: "2026-11-01T00:00:00Z",
  decidedBy: "u1",
};

describe("warranty client", () => {
  it("files, submits, decides and lists claims", async () => {
    const t = transport({
      create_warranty_claim: claim,
      submit_warranty_claim: { ...claim, status: "submitted" },
      decide_warranty_claim: claim,
      list_warranty_claims: [
        claim,
        {
          id: "c2",
          organizationId: "org-1",
          title: "Other",
          assetId: "a2",
          amount: "1",
          currency: "EUR",
          status: "draft",
        },
      ],
    });

    const warranty = createWarranty({ transport: t, tenant: "org-1" });

    const created = await warranty.createClaim({
      title: "Broken seal",
      assetId: "a1",
      amount: 1000n,
      currency: "EUR",
      supplierId: "s1",
      manufacturer: "Acme",
    });

    expect(created.ok ? created.data.status : created.error.hint).toBe(
      "approved",
    );
    expect(t.calls[0]).toMatchObject({
      fn: "create_warranty_claim",
      args: { tenant: "org-1" },
    });

    await warranty.submit("c1");
    await warranty.decide("c1", "approved", "wear");
    await warranty.decide("c1", "closed");

    const listed = await warranty.list({
      status: "approved",
      assetId: "a1",
      limit: 10,
    });

    expect(listed.ok ? listed.data : []).toHaveLength(2);

    const bare = await warranty.createClaim({
      title: "Loose hinge",
      assetId: "a2",
      amount: 1n,
      currency: "EUR",
    });

    const open = await warranty.list();

    expect(bare.ok).toBe(true);
    expect(open.ok ? open.data : []).toHaveLength(2);
  });

  it("refuses a claim when the caller has no organization", async () => {
    const t = transport({});
    const warranty = createWarranty({ transport: t });

    const result = await warranty.createClaim({
      title: "Broken seal",
      assetId: "a1",
      amount: 1000n,
      currency: "EUR",
    });

    expect(result.ok ? undefined : result.error.hint).toBe("TENANT_REQUIRED");
  });

  it("records manufacturer feedback, credits the work order and keeps labour codes", async () => {
    const t = transport({
      record_warranty_feedback: {
        ...claim,
        reference: "MFR-1",
        feedback: [
          {
            id: "f1",
            status: "in_review",
            message: "Checking",
            reference: "MFR-1",
            createdAt: "2026-11-02T08:00:00Z",
          },
        ],
        lines: [
          {
            id: "l1",
            kind: "labour",
            description: "Swap",
            quantity: "1",
            amount: "300",
            labourCode: "T-21-04",
            labourMinutes: 180,
          },
        ],
      },
      credit_warranty_claim: { ...claim, creditedAmount: "600" },
      list_warranty_credits: [
        {
          id: "k1",
          claimId: "c1",
          sourceType: "work_order",
          sourceId: "wo1",
          amount: "600",
          currency: "EUR",
          note: "Parts",
          createdAt: "2026-11-03T08:00:00Z",
        },
      ],
    });

    const warranty = createWarranty({ transport: t, tenant: "org-1" });

    const reviewed = await warranty
      .recordFeedback({
        claimId: "c1",
        status: "in_review",
        message: "Checking",
        reference: "MFR-1",
      })
      .orThrow();

    const credited = await warranty
      .credit({ claimId: "c1", amount: 600n, note: "Parts" })
      .orThrow();

    const credits = await warranty
      .creditsOf({ type: "work_order", id: "wo1" })
      .orThrow();

    expect(reviewed.feedback).toEqual([
      expect.objectContaining({ status: "in_review", message: "Checking" }),
    ]);
    expect(reviewed.lines[0]).toMatchObject({
      labourCode: "T-21-04",
      labourMinutes: 180,
    });
    expect(credited.creditedAmount).toBe(600n);
    expect(credits).toEqual([
      expect.objectContaining({
        amount: 600n,
        source: { type: "work_order", id: "wo1" },
      }),
    ]);
    expect(t.calls[1]?.args).toMatchObject({ claim_id: "c1", amount: "600" });
    expect(t.calls[2]?.args).toMatchObject({
      tenant: "org-1",
      source_type: "work_order",
      source_id: "wo1",
    });
  });

  it("sends labour codes with the lines", async () => {
    const t = transport({ create_warranty_claim: claim });

    await createWarranty({ transport: t, tenant: "org-1" })
      .createClaim({
        title: "Gearbox",
        assetId: "a1",
        currency: "EUR",
        manufacturer: "Acme",
        lines: [
          {
            kind: "labour",
            description: "Swap",
            amount: 300n,
            labourCode: "T-21-04",
            labourMinutes: 180,
          },
        ],
      })
      .orThrow();

    expect(t.calls[0]?.args).toMatchObject({
      input: {
        lines: [{ labourCode: "T-21-04", labourMinutes: 180, amount: "300" }],
      },
    });
  });
});
