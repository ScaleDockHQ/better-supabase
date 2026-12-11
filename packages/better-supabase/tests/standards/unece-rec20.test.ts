import { describe, expect, it } from "vitest";

import { isUnitCode, unitCodeOf } from "../../src/commerce/units.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`UN/ECE Recommendation 20 (${SPEC_PINS.unecerec20})`, () => {
  it("knows the common codes and maps everyday names to them", () => {
    expect(isUnitCode("H87")).toBe(true);
    expect(isUnitCode("C62")).toBe(true);
    expect(unitCodeOf("kg")).toBe("KGM");
    expect(unitCodeOf("hur")).toBe("HUR");
  });

  it("refuses a unit it can't name instead of guessing", () => {
    expect(unitCodeOf("bunch of things")).toBeUndefined();
  });
});
