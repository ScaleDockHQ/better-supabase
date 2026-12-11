import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  isTaxCategoryCode,
  UNCL5305_VAT_CATEGORIES,
  VATEX_CODES,
} from "../../src/e-invoicing/vat-categories.ts";

describe(`UNCL5305 VAT categories (${SPEC_PINS.uncl5305})`, () => {
  it("lists the EN 16931 subset of duty or tax categories", () => {
    expect(Object.keys(UNCL5305_VAT_CATEGORIES).toSorted()).toEqual(
      ["AE", "E", "G", "K", "L", "M", "O", "S", "Z"].toSorted(),
    );
    expect(isTaxCategoryCode("S")).toBe(true);
    expect(isTaxCategoryCode("X")).toBe(false);
  });

  it("names the VATEX reverse-charge and intra-community codes", () => {
    expect(Object.keys(VATEX_CODES)).toEqual(
      expect.arrayContaining(["VATEX-EU-AE", "VATEX-EU-IC", "VATEX-EU-G"]),
    );
  });
});
