import { describe, expect, it } from "vitest";

import { identifier } from "../../src/commerce/sepa-text.ts";

describe("identifier", () => {
  it("keeps an id in the SEPA set as given", () => {
    expect(identifier("MNDT-2026/0001", "mandateReference")).toBe(
      "MNDT-2026/0001",
    );
  });

  it("refuses a character outside the SEPA set instead of replacing it", () => {
    expect(() => identifier("MNDT_1", "mandateReference")).toThrow(
      /mandateReference/,
    );
    expect(() => identifier("Müller-1", "endToEndId")).toThrow(/endToEndId/);
  });

  it("refuses a slash at either end and a double slash", () => {
    expect(() => identifier("/MNDT1", "mandateReference")).toThrow(RangeError);
    expect(() => identifier("MNDT1/", "mandateReference")).toThrow(RangeError);
    expect(() => identifier("MN//DT1", "mandateReference")).toThrow(RangeError);
  });
});
