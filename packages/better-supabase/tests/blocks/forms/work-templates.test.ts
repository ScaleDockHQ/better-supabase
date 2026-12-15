import { describe, expect, it } from "vitest";

import {
  co2Equivalent,
  FIELD_FORM_TEMPLATES,
  formDefinitionProblems,
  isFormDefinition,
  leakCheckIntervalMonths,
  REFRIGERANT_GWP,
  validateAnswers,
  formSchema,
} from "../../../src/blocks/forms/index.ts";

describe("field work form templates", () => {
  it("are valid form definitions with unique slugs", () => {
    expect(new Set(FIELD_FORM_TEMPLATES.map((t) => t.slug)).size).toBe(
      FIELD_FORM_TEMPLATES.length,
    );

    for (const template of FIELD_FORM_TEMPLATES) {
      expect(isFormDefinition(template.definition)).toBe(true);
      expect(formDefinitionProblems(template.definition)).toEqual([]);
    }
  });

  it("makes the F-gas form ask for the leak only when one was found", () => {
    const fgas = FIELD_FORM_TEMPLATES.find((t) => t.slug === "fgas-leak-check");
    const schema = formSchema(fgas!.definition);

    const base = {
      location: "Roof",
      performedOn: "2026-12-01",
      refrigerant: "R410A",
      chargeKg: 12,
      gwp: REFRIGERANT_GWP["R410A"],
      co2EquivalentTonnes: co2Equivalent(12, 2088),
      leakFound: "no",
      technicianName: "A. Tech",
      certificateNumber: "F-1",
      signed: true,
    };

    expect(validateAnswers(schema, base)).toEqual([]);
    expect(
      validateAnswers(schema, { ...base, leakFound: "yes" }).length,
    ).toBeGreaterThan(0);
    expect(
      validateAnswers(schema, {
        ...base,
        leakFound: "yes",
        leakLocation: "Valve",
      }),
    ).toEqual([]);
  });
});

describe("F-gas arithmetic", () => {
  it("converts a charge to tonnes of CO2 equivalent", () => {
    expect(co2Equivalent(12, 2088)).toBe(25.056);
    expect(co2Equivalent(0, 2088)).toBe(0);
    expect(() => co2Equivalent(-1, 3)).toThrow(RangeError);
  });

  it("sets the leak check interval by CO2 equivalent", () => {
    expect(leakCheckIntervalMonths(4.9)).toBeUndefined();
    expect(leakCheckIntervalMonths(5)).toBe(12);
    expect(leakCheckIntervalMonths(49.9)).toBe(12);
    expect(leakCheckIntervalMonths(50)).toBe(6);
    expect(leakCheckIntervalMonths(500)).toBe(3);
    expect(leakCheckIntervalMonths(50, { leakDetection: true })).toBe(12);
    expect(leakCheckIntervalMonths(8, { hermetic: true })).toBeUndefined();
    expect(leakCheckIntervalMonths(12, { hermetic: true })).toBe(12);
  });
});
