import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import type { OcrExtraction } from "../../../src/blocks/invoices/purchase-inbox.ts";

import {
  inboxAddress,
  memoryOcr,
  ocrBill,
  purchaseApproval,
  purchaseOcrOf,
  resolveInboxAddress,
} from "../../../src/blocks/invoices/purchase-inbox.ts";
import { money } from "../../../src/commerce/money.ts";

const ORG = "6f1c2a3e-8d4b-4f7a-9c0e-1a2b3c4d5e6f";
const options = { domain: "inbox.example.com", secret: "s3cret" };

describe("inbox address", () => {
  it("is unique per organization and resolves back to it", async () => {
    const address = await inboxAddress(ORG, options);
    const other = await inboxAddress(ORG.replace("6f1c", "7f1c"), options);

    expect(address).toMatch(
      /^bills-[\da-f]{32}-[\da-f]{10}@inbox\.example\.com$/,
    );
    expect(address).not.toBe(other);
    expect(await inboxAddress(ORG, options)).toBe(address);
    expect(await resolveInboxAddress(address, options)).toBe(ORG);
  });

  it("ignores case, display names and plus tags when resolving", async () => {
    const address = await inboxAddress(ORG, options);
    const [local, host] = address.split("@");

    expect(
      await resolveInboxAddress(
        `Bills <${local!.toUpperCase()}+x@${host!.toUpperCase()}>`,
        options,
      ),
    ).toBe(ORG);
  });

  it.each([
    ["a forged check", (a: string) => a.replace(/.{10}@/, "0000000000@")],
    ["another domain", (a: string) => a.replace("example.com", "evil.com")],
    ["no prefix", (a: string) => a.replace("bills-", "x-")],
    ["garbage", () => "nobody@inbox.example.com"],
  ])("does not resolve %s", async (_name, change) => {
    expect(
      await resolveInboxAddress(
        change(await inboxAddress(ORG, options)),
        options,
      ),
    ).toBeUndefined();
  });

  it("does not resolve with another secret", async () => {
    const address = await inboxAddress(ORG, options);

    expect(
      await resolveInboxAddress(address, { ...options, secret: "other" }),
    ).toBeUndefined();
  });

  it("refuses an id that is not a uuid", async () => {
    await expect(inboxAddress("org-1", options)).rejects.toThrow(RangeError);
  });
});

const evidence = (page = 1, confidence = 0.98) => ({
  page,
  box: { x: 0.1, y: 0.2, width: 0.3, height: 0.05 },
  confidence,
});

const extraction = (over: Partial<OcrExtraction> = {}): OcrExtraction => ({
  supplierName: { value: "Bouw BV", evidence: evidence() },
  supplierVatId: { value: "NL123456789B01", evidence: evidence() },
  identifier: { value: "F-2026-1", evidence: evidence() },
  issuedOn: {
    value: Temporal.PlainDate.from("2026-12-01"),
    evidence: evidence(),
  },
  dueOn: { value: Temporal.PlainDate.from("2026-12-31"), evidence: evidence() },
  total: { value: money(12_100n, "EUR"), evidence: evidence() },
  taxTotal: { value: money(2100n, "EUR"), evidence: evidence() },
  ...over,
});

describe("ocrBill", () => {
  it("makes a draft purchase bill and keeps the evidence of every field", () => {
    const bill = ocrBill(extraction());

    expect(bill.input).toMatchObject({
      direction: "purchase",
      supplierReference: "F-2026-1",
      currency: "EUR",
      termsDays: 30,
    });
    expect(bill.lines).toEqual([
      {
        description: "Bouw BV F-2026-1",
        quantity: 1,
        unitAmount: money(10_000n, "EUR"),
      },
    ]);
    expect(bill.review).toEqual([]);
    expect(bill.evidence["identifier"]).toEqual(evidence());
    expect(Object.keys(bill.evidence).toSorted()).toEqual([
      "dueOn",
      "identifier",
      "issuedOn",
      "supplierName",
      "supplierVatId",
      "taxTotal",
      "total",
    ]);
  });

  it("lists fields below the confidence threshold and missing fields for review", () => {
    const bill = ocrBill(
      extraction({
        total: { value: money(12_100n, "EUR"), evidence: evidence(2, 0.6) },
        dueOn: undefined,
        identifier: undefined,
      }),
      { minConfidence: 0.9 },
    );

    expect(bill.review).toEqual([
      { field: "identifier", reason: "missing" },
      { field: "total", reason: "low_confidence", confidence: 0.6 },
    ]);
    expect(bill.input.supplierReference).toBeUndefined();
  });

  it("uses the lines the extraction found", () => {
    const bill = ocrBill(
      extraction({
        lines: [
          {
            description: { value: "Metselwerk", evidence: evidence() },
            quantity: { value: 10, evidence: evidence() },
            unitAmount: { value: money(1000n, "EUR"), evidence: evidence() },
          },
        ],
      }),
    );

    expect(bill.lines).toEqual([
      {
        description: "Metselwerk",
        quantity: 10,
        unitAmount: money(1000n, "EUR"),
      },
    ]);
    expect(bill.evidence["lines.0.description"]).toEqual(evidence());
  });

  it.each([
    ["page 0", { ...evidence(), page: 0 }],
    ["confidence above 1", evidence(1, 1.2)],
    [
      "a box outside the page",
      { ...evidence(), box: { x: 0.9, y: 0.2, width: 0.3, height: 0.1 } },
    ],
  ])("refuses a field with %s", (_name, bad) => {
    expect(() =>
      ocrBill(
        extraction({ total: { value: money(1n, "EUR"), evidence: bad } }),
      ),
    ).toThrow(RangeError);
  });
});

describe("purchaseOcrOf and memoryOcr", () => {
  it("returns the extraction it was given", async () => {
    const ocr = purchaseOcrOf(memoryOcr(extraction()));

    expect(
      await ocr.extract({
        file: { bytes: new Uint8Array([1]), mimeType: "application/pdf" },
        organizationId: ORG,
      }),
    ).toEqual(extraction());
  });

  it("refuses another contract version", () => {
    expect(() =>
      // @ts-expect-error apiVersion 2 is not a contract version
      purchaseOcrOf({ apiVersion: 2, key: "x", extract: () => undefined }),
    ).toThrow(/API 2/);
  });
});

describe("purchaseApproval", () => {
  const stages = [
    { key: "check", kind: "approval", approvers: ["a", "b", "c"], required: 2 },
    { key: "pay", kind: "payment", approvers: ["a", "d"], required: 1 },
  ] as const;

  const at = Temporal.Instant.from("2026-12-02T10:00:00Z");

  const decide = (
    stage: string,
    userId: string,
    decision: "approve" | "reject" = "approve",
  ) => ({ stage, userId, decision, at });

  it("starts at the first stage", () => {
    const plan = purchaseApproval({ stages, decisions: [], requestedBy: "x" });

    expect(plan.status).toBe("pending");
    expect(plan.current).toBe("check");
    expect(plan.stages.map((s) => [s.key, s.status, s.needed])).toEqual([
      ["check", "pending", 2],
      ["pay", "waiting", 1],
    ]);
  });

  it("needs two distinct people on a stage", () => {
    const plan = purchaseApproval({
      stages,
      decisions: [decide("check", "a"), decide("check", "a")],
      requestedBy: "x",
    });

    expect(plan.stages[0]).toMatchObject({
      status: "pending",
      approvedBy: ["a"],
      needed: 1,
    });
  });

  it("opens the payment stage once the approvals are in and completes after it", () => {
    const approved = purchaseApproval({
      stages,
      decisions: [decide("check", "a"), decide("check", "b")],
      requestedBy: "x",
    });

    expect(approved.current).toBe("pay");

    const paid = purchaseApproval({
      stages,
      decisions: [
        decide("check", "a"),
        decide("check", "b"),
        decide("pay", "d"),
      ],
      requestedBy: "x",
    });

    expect(paid.status).toBe("complete");
    expect(paid.current).toBeUndefined();
  });

  it("keeps the person who approved a stage from releasing the payment", () => {
    const plan = purchaseApproval({
      stages,
      decisions: [
        decide("check", "a"),
        decide("check", "b"),
        decide("pay", "a"),
      ],
      requestedBy: "x",
    });

    expect(plan.status).toBe("pending");
    expect(plan.issues).toEqual([
      {
        decision: decide("pay", "a"),
        reason: "already_approved_earlier_stage",
      },
    ]);
  });

  it("does not let the requester or a stranger decide", () => {
    const plan = purchaseApproval({
      stages,
      decisions: [
        decide("check", "a"),
        decide("check", "z"),
        decide("check", "x"),
      ],
      requestedBy: "a",
    });

    expect(plan.stages[0]?.approvedBy).toEqual([]);
    expect(plan.issues.map((i) => i.reason)).toEqual([
      "requester",
      "not_an_approver",
      "not_an_approver",
    ]);
  });

  it("ignores a decision on a stage that is not open", () => {
    const plan = purchaseApproval({
      stages,
      decisions: [decide("pay", "d")],
      requestedBy: "x",
    });

    expect(plan.status).toBe("pending");
    expect(plan.issues.map((i) => i.reason)).toEqual(["stage_not_open"]);
  });

  it("stops at a rejection", () => {
    const plan = purchaseApproval({
      stages,
      decisions: [decide("check", "b", "reject"), decide("check", "a")],
      requestedBy: "x",
    });

    expect(plan.status).toBe("rejected");
    expect(plan.stages[0]?.status).toBe("rejected");
    expect(plan.current).toBeUndefined();
  });

  it("completes at once without stages", () => {
    expect(
      purchaseApproval({ stages: [], decisions: [], requestedBy: "x" }).status,
    ).toBe("complete");
  });
});
