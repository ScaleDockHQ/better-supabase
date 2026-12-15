import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { isUcumUnit } from "../../src/fhir/shared.ts";

describe(`UCUM ${SPEC_PINS.ucum}`, () => {
  it.each(["mg/dL", "mm[Hg]", "/min", "10*3/uL", "%", "kg.m-2", "k[UA]/L"])(
    "accepts the UCUM expression %s",
    (unit) => {
      expect(isUcumUnit(unit)).toBe(true);
    },
  );

  it.each(["mg dl", "", "beats per minute"])("refuses %j", (unit) => {
    expect(isUcumUnit(unit)).toBe(false);
  });
});
