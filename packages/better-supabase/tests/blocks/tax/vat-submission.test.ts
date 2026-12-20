import { describe, expect, it } from "vitest";

import type { VatSubmissionPayload } from "../../../src/blocks/tax/vat-submission.ts";

import { nlVatReturn } from "../../../src/blocks/tax/nl-vat.ts";
import {
  memoryVatSubmission,
  vatSubmissionOf,
} from "../../../src/blocks/tax/vat-submission.ts";

const payload = (overrides: Partial<VatSubmissionPayload> = {}) => ({
  kind: "vat-return" as const,
  taxpayer: { vatNumber: "NL123456789B01" },
  period: {
    since: Temporal.PlainDate.from("2026-10-01"),
    until: Temporal.PlainDate.from("2026-12-31"),
    label: "2026-Q4",
  },
  currency: "EUR",
  sequence: 1,
  supplement: false,
  vatReturn: nlVatReturn({ boxes: [{ box: "1a", base: 10_000n, tax: 2100n }] }),
  ...overrides,
});

describe("memoryVatSubmission", () => {
  it("keeps what it received and answers with a reference", async () => {
    const port = memoryVatSubmission();
    const receipt = await port.submit(payload());

    expect(receipt.ok && receipt.data.reference).toBe("memory-1");
    expect(receipt.ok && receipt.data.status).toBe("accepted");
    expect(port.submissions).toHaveLength(1);
    expect(port.submissions[0]?.payload.period.label).toBe("2026-Q4");
  });

  it("can answer pending and settle later", async () => {
    const port = memoryVatSubmission({ answer: "pending" });
    const receipt = await port.submit(payload());

    expect(receipt.ok && receipt.data.status).toBe("pending");

    port.settle({
      reference: "memory-1",
      status: "rejected",
      messages: ["Rubriek 1a is not valid"],
    });

    const status = await port.status({ reference: "memory-1" });

    expect(status.ok && status.data.status).toBe("rejected");
    expect(status.ok && status.data.messages).toEqual([
      "Rubriek 1a is not valid",
    ]);
  });

  it("fails the status of an unknown reference", async () => {
    const status = await memoryVatSubmission().status({ reference: "nope" });

    expect(status.ok).toBe(false);
  });

  it("rejects a payload without the figures of its kind", async () => {
    const receipt = await memoryVatSubmission().submit(
      payload({ vatReturn: undefined }),
    );

    expect(receipt.ok).toBe(false);
  });
});

describe("vatSubmissionOf", () => {
  it("accepts a port of API 1 and refuses another version", () => {
    const port = memoryVatSubmission();

    expect(vatSubmissionOf(port)).toBe(port);
    expect(() =>
      // SAFETY: a deliberately wrong version to reach the guard.
      vatSubmissionOf({ ...port, apiVersion: 2 as unknown as 1 }),
    ).toThrow(/API 2/);
  });
});
