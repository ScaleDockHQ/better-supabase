import { describe, expect, it } from "vitest";

import {
  RGS_REFERENCE,
  isRgsCode,
  rgsReferenceOf,
  rgsSide,
  suggestRgsCode,
} from "../../../src/blocks/accounting/rgs.ts";

describe("RGS reference subset", () => {
  it("has unique, well-formed codes with a Dutch name", () => {
    const codes = RGS_REFERENCE.map((item) => item.code);

    expect(new Set(codes).size).toBe(codes.length);
    expect(codes.every((code) => isRgsCode(code))).toBe(true);
    expect(RGS_REFERENCE.every((item) => item.name.length > 0)).toBe(true);
    expect(RGS_REFERENCE.length).toBeLessThan(60);
  });

  it("looks a code up", () => {
    expect(rgsReferenceOf("BLimBan")?.name).toBe("Bank");
    expect(rgsReferenceOf("Nope")).toBeUndefined();
  });

  it("tells balance sheet codes from profit and loss codes", () => {
    expect(rgsSide("BLimBan")).toBe("balance");
    expect(rgsSide("WOmz")).toBe("result");
    expect(rgsSide("XYZ")).toBeUndefined();
  });

  it("checks the shape of a code", () => {
    expect(isRgsCode("BLimBan")).toBe(true);
    expect(isRgsCode("blimban")).toBe(false);
    expect(isRgsCode("B")).toBe(false);
    expect(isRgsCode("BLim Ban")).toBe(false);
  });
});

describe("suggestRgsCode", () => {
  it("maps an account role to a code", () => {
    expect(suggestRgsCode({ type: "asset", roles: ["bank"] })?.code).toBe(
      "BLimBan",
    );
    expect(suggestRgsCode({ type: "income", roles: ["revenue"] })?.code).toBe(
      "WOmz",
    );
    expect(
      suggestRgsCode({ type: "liability", roles: ["tax_payable"] })?.code,
    ).toBe("BSchBepBtw");
  });

  it("falls back to the subtype, then the type", () => {
    expect(
      suggestRgsCode({ type: "asset", subtype: "cash", roles: [] })?.code,
    ).toBe("BLimKas");
    expect(suggestRgsCode({ type: "equity", roles: [] })?.code).toBe("BEiv");
    expect(suggestRgsCode({ type: "expense", roles: [] })?.code).toBe("WBed");
  });

  it("suggests nothing for a suspense account", () => {
    expect(
      suggestRgsCode({ type: "asset", roles: ["suspense"] }),
    ).toBeUndefined();
  });

  it("only suggests codes on the reference list", () => {
    for (const roles of [
      ["bank"],
      ["receivable"],
      ["fx_gain"],
      ["cogs"],
    ] as const) {
      const code = suggestRgsCode({ type: "asset", roles })?.code;

      expect(code === undefined || rgsReferenceOf(code) !== undefined).toBe(
        true,
      );
    }
  });
});
