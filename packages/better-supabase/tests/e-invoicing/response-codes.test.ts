import { describe, expect, it } from "vitest";

import {
  INVOICE_RESPONSE_CODES,
  invoiceResponseStatus,
} from "../../src/e-invoicing/response-codes.ts";

describe("invoiceResponseStatus", () => {
  it.each([
    ["AB", "delivered"],
    ["IP", "delivered"],
    ["UQ", "delivered"],
    ["CA", "approved"],
    ["AP", "approved"],
    ["PD", "approved"],
    ["RE", "rejected"],
  ] as const)("maps %s to %s", (code, state) => {
    expect(invoiceResponseStatus({ code, reasons: [] }).state).toBe(state);
  });

  it("joins the reasons for a rejection", () => {
    expect(
      invoiceResponseStatus({
        code: "RE",
        reasons: [{ code: "REF", text: "Wrong PO" }, { code: "SYN" }],
      }),
    ).toEqual({ state: "rejected", reason: "REF: Wrong PO; SYN" });
  });

  it("lists every code", () => {
    expect(Object.keys(INVOICE_RESPONSE_CODES)).toEqual([
      "AB",
      "IP",
      "UQ",
      "CA",
      "RE",
      "AP",
      "PD",
    ]);
  });
});

describe("invoiceResponseStatus for a message level response", () => {
  it("says only whether the document could be read", () => {
    const kind = "message_level_response";

    expect(invoiceResponseStatus({ kind, code: "AP", reasons: [] })).toEqual({
      state: "delivered",
    });
    expect(
      invoiceResponseStatus({ kind, code: "RE", reasons: [{ code: "SYN" }] }),
    ).toEqual({ state: "rejected", reason: "SYN" });
  });
});
