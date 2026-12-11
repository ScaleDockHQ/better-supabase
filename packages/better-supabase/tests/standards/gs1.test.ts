import { describe, expect, it } from "vitest";

import {
  gs1CheckDigit,
  gs1DigitalLink,
  parseGtin,
} from "../../src/commerce/gs1.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`GS1 General Specifications (${SPEC_PINS.gs1GenSpecs})`, () => {
  it("computes the mod-10 check digit (7.9)", () => {
    expect(gs1CheckDigit("629104150021")).toBe(3);
    expect(parseGtin("6291041500213")).toBe("06291041500213");
    expect(parseGtin("6291041500214")).toBeUndefined();
  });

  it("builds a Digital Link URI with the GTIN as a 14-digit key", () => {
    expect(gs1DigitalLink({ gtin: "6291041500213" })).toBe(
      "https://id.gs1.org/01/06291041500213",
    );
  });
});
