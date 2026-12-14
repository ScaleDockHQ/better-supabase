import { describe, expect, it } from "vitest";

import { createTax } from "../../../src/blocks/tax/index.ts";
import { nlVatReturn } from "../../../src/blocks/tax/nl-vat.ts";
import { memoryVatSubmission } from "../../../src/blocks/tax/vat-submission.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-30T10:00:00Z";

const FILED = nlVatReturn({
  boxes: [
    { box: "1a", base: 100_000n, tax: 21_000n },
    { box: "5b", base: 0n, tax: 5000n },
  ],
});

const encoded = (value: ReturnType<typeof nlVatReturn>) => ({
  rubrieken: value.rubrieken.map((item) => ({
    rubriek: item.rubriek,
    base: item.base.toString(),
    ...(item.tax === undefined ? {} : { tax: item.tax.toString() }),
  })),
  owed: value.owed.toString(),
  deductible: value.deductible.toString(),
  subtotal: value.subtotal.toString(),
  smallBusinessReduction: value.smallBusinessReduction.toString(),
  priorEstimate: value.priorEstimate.toString(),
  currentEstimate: value.currentEstimate.toString(),
  payable: value.payable.toString(),
  unmapped: value.unmapped,
});

const row = (overrides: Record<string, unknown> = {}) => ({
  id: "f1",
  organizationId: "org-1",
  legalEntityId: null,
  kind: "vat-return",
  periodStart: "2026-10-01",
  periodEnd: "2026-12-31",
  sequence: 1,
  label: "2026-Q4",
  currency: "EUR",
  status: "accepted",
  reference: "dp-1",
  payload: { vatReturn: encoded(FILED) },
  filedBy: null,
  filedAt: AT,
  supplement: false,
  ...overrides,
});

const PERIOD = {
  since: Temporal.PlainDate.from("2026-10-01"),
  until: Temporal.PlainDate.from("2026-12-31"),
  label: "2026-Q4",
};

describe("tax VAT filings", () => {
  it("lists the filings with their figures decoded", async () => {
    const tax = createTax({
      transport: fieldsTransport({ list_vat_filings: () => [row()] }),
      tenant: "org-1",
    });

    const filings = await tax.vatFilings({ kind: "vat-return" }).orThrow();

    expect(filings[0]?.sequence).toBe(1);
    expect(filings[0]?.vatReturn?.payable).toBe(16_000n);
    expect(filings[0]?.periodStart.toString()).toBe("2026-10-01");
  });

  it("submits through the port, then records the receipt", async () => {
    const transport = fieldsTransport({
      list_vat_filings: () => [],
      record_vat_filing: () => row({ reference: "memory-1" }),
    });

    const submission = memoryVatSubmission();
    const tax = createTax({ transport, tenant: "org-1" });

    const filing = await tax
      .fileVat({
        submission,
        kind: "vat-return",
        taxpayer: { vatNumber: "NL123456789B01" },
        period: PERIOD,
        currency: "EUR",
        vatReturn: FILED,
      })
      .orThrow();

    expect(filing.reference).toBe("memory-1");
    expect(submission.submissions[0]?.payload).toMatchObject({
      sequence: 1,
      supplement: false,
    });

    const record = transport.calls.find(([fn]) => fn === "record_vat_filing");

    expect(record?.[1]).toMatchObject({
      tenant: "org-1",
      kind: "vat-return",
      since: "2026-10-01",
      until: "2026-12-31",
      status: "accepted",
      reference: "memory-1",
    });

    const payload = record?.[1]["payload"] as {
      vatReturn: { payable: string };
    };

    expect(payload.vatReturn.payable).toBe("16000");
  });

  it("files a period that was filed again as the next supplement", async () => {
    const transport = fieldsTransport({
      list_vat_filings: () => [row()],
      record_vat_filing: () => row({ sequence: 2, supplement: true }),
    });

    const submission = memoryVatSubmission();
    const tax = createTax({ transport, tenant: "org-1" });

    await tax
      .fileVat({
        submission,
        kind: "vat-return",
        taxpayer: { vatNumber: "NL123456789B01" },
        period: PERIOD,
        currency: "EUR",
        vatReturn: FILED,
      })
      .orThrow();

    expect(submission.submissions[0]?.payload).toMatchObject({
      sequence: 2,
      supplement: true,
    });
  });

  it("records a rejection without making it the baseline", async () => {
    const transport = fieldsTransport({
      list_vat_filings: () => [],
      record_vat_filing: (args) => row({ status: args["status"] }),
    });

    const tax = createTax({ transport, tenant: "org-1" });

    const filing = await tax
      .fileVat({
        submission: memoryVatSubmission({ answer: "rejected" }),
        kind: "vat-return",
        taxpayer: { vatNumber: "NL123456789B01" },
        period: PERIOD,
        currency: "EUR",
        vatReturn: FILED,
      })
      .orThrow();

    expect(filing.status).toBe("rejected");
  });

  it("refuses a filing without the figures of its kind", async () => {
    const tax = createTax({
      transport: fieldsTransport({ list_vat_filings: () => [] }),
      tenant: "org-1",
    });

    const result = await tax.fileVat({
      submission: memoryVatSubmission(),
      kind: "icp",
      taxpayer: { vatNumber: "NL123456789B01" },
      period: PERIOD,
      currency: "EUR",
    });

    expect(result.ok).toBe(false);
  });

  it("reports the difference to the latest accepted filing of the period", async () => {
    const changed = nlVatReturn({
      boxes: [
        { box: "1a", base: 100_000n, tax: 21_000n },
        { box: "5b", base: 0n, tax: 7000n },
      ],
    });

    const tax = createTax({
      transport: fieldsTransport({
        list_vat_filings: () => [
          row({ id: "f3", sequence: 3, status: "rejected" }),
          row({ id: "f2", sequence: 2 }),
          row({
            id: "f1",
            sequence: 1,
            payload: { vatReturn: encoded(changed) },
          }),
        ],
      }),
      tenant: "org-1",
    });

    const result = await tax
      .vatCorrection({ period: PERIOD, current: changed })
      .orThrow();

    expect(result.filing?.id).toBe("f2");
    expect(result.correction.netDifference).toBe(-2000n);
    expect(result.correction.differences.map((item) => item.rubriek)).toEqual([
      "5b",
      "5c",
      "5g",
    ]);
  });

  it("has nothing to correct for a period that was never filed", async () => {
    const tax = createTax({
      transport: fieldsTransport({ list_vat_filings: () => [] }),
      tenant: "org-1",
    });

    const result = await tax
      .vatCorrection({ period: PERIOD, current: FILED })
      .orThrow();

    expect(result.filing).toBeUndefined();
    expect(result.correction.changed).toBe(false);
  });
});
