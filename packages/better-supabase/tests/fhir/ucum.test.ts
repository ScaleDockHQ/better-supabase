import { describe, expect, it } from "vitest";

import { isUcumUnit } from "../../src/fhir/index.ts";

describe("isUcumUnit", () => {
  it.each([
    "mg/dL",
    "mm[Hg]",
    "10*3/uL",
    "{beats}/min",
    "/min",
    "kg/m2",
    "mmol/L",
    "%",
    "Cel",
    "[degF]",
    "[lb_av]",
    "m[IU]/mL",
    "s-1",
    "kg.m/s2",
    "(m.kg)/s",
    "1",
    "{score}",
    "ug/(kg.min)",
  ])("accepts %s", (unit) => {
    expect(isUcumUnit(unit)).toBe(true);
  });

  it.each([
    "",
    "beats per minute",
    "bpm",
    "lbs",
    "kmin",
    "k[lb_av]",
    "mg//dL",
    "mg/dL)",
    "[unknown]",
    "°C",
  ])("refuses %s", (unit) => {
    expect(isUcumUnit(unit)).toBe(false);
  });
});
