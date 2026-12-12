import { describe, expect, it } from "vitest";

import { createPromotions } from "../../../src/blocks/promotions/index.ts";

function setup(answer: (fn: string) => unknown) {
  const calls: [string, Record<string, unknown>][] = [];

  const promotions = createPromotions({
    transport: {
      call(_schema: string, fn: string, args: Record<string, unknown>) {
        calls.push([fn, args]);

        return Promise.resolve(answer(fn));
      },
    },
  });

  return { promotions, calls };
}

const QUOTE = { type: "quote", id: "q1" } as const;

const ROWS = [
  {
    id: "d1",
    kind: "percentage",
    discountBps: 1000,
    amount: null,
    currency: null,
    label: "Loyal",
    promotionId: null,
    codeId: null,
    sequence: 1,
  },
  {
    id: "d2",
    kind: "fixed",
    discountBps: null,
    amount: "500",
    currency: "EUR",
    label: null,
    promotionId: "p1",
    codeId: "c1",
    sequence: 2,
  },
];

describe("promotions document discounts", () => {
  it("sets and lists discounts with money in minor units", async () => {
    const { promotions, calls } = setup(() => ROWS);

    const set = await promotions
      .setDocumentDiscounts({
        document: QUOTE,
        discounts: [
          { kind: "percentage", discountBps: 1000, label: "Loyal" },
          { kind: "fixed", amount: { amount: 500n, currency: "EUR" } },
        ],
      })
      .orThrow();

    expect(calls[0]).toEqual([
      "set_document_discounts",
      {
        subject_type: "quote",
        subject_id: "q1",
        discounts: [
          { kind: "percentage", discountBps: 1000, label: "Loyal" },
          { kind: "fixed", amount: "500", currency: "EUR", label: null },
        ],
      },
    ]);
    expect(set[1]).toEqual({
      id: "d2",
      kind: "fixed",
      discountBps: null,
      amount: { amount: 500n, currency: "EUR" },
      label: null,
      promotionId: "p1",
      codeId: "c1",
      sequence: 2,
    });
    expect(set[0]?.amount).toBeNull();

    const listed = await promotions.listDocumentDiscounts(QUOTE).orThrow();

    expect(listed).toHaveLength(2);
    expect(calls[1]).toEqual([
      "list_document_discounts",
      { subject_type: "quote", subject_id: "q1" },
    ]);
  });

  it("applies and removes a code on a document", async () => {
    const { promotions, calls } = setup((fn) =>
      fn === "apply_document_promotion"
        ? {
            discountId: "d2",
            promotionId: "p1",
            codeId: "c1",
            code: "SPRING",
            applied: true,
            amount: "4500",
          }
        : true,
    );

    const applied = await promotions
      .applyDocumentCode({
        document: { type: "invoice", id: "i1" },
        code: "spring",
      })
      .orThrow();

    expect(applied).toEqual({
      discountId: "d2",
      promotionId: "p1",
      codeId: "c1",
      code: "SPRING",
      applied: true,
      amount: 4500n,
    });
    expect(
      await promotions
        .removeDocumentCode({ document: QUOTE, code: "SPRING" })
        .orThrow(),
    ).toBe(true);
    expect(calls.map(([fn, args]) => [fn, args["subject_type"]])).toEqual([
      ["apply_document_promotion", "invoice"],
      ["remove_document_promotion", "quote"],
    ]);
  });
});
