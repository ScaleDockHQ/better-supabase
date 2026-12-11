import { describe, expect, it } from "vitest";

import {
  isUnitCode,
  UNECE_REC20,
  unitCodeOf,
} from "../../src/commerce/units.ts";

describe("unitCodeOf", () => {
  it("reads codes in any case and everyday names", () => {
    expect(unitCodeOf("HUR")).toBe("HUR");
    expect(unitCodeOf(" kgm ")).toBe("KGM");
    expect(unitCodeOf("hours")).toBe("HUR");
    expect(unitCodeOf("Days")).toBe("DAY");
    expect(unitCodeOf("m²")).toBe("MTK");
    expect(unitCodeOf("lump  sum")).toBe("LS");
    expect(unitCodeOf("pcs")).toBe("H87");
  });

  it("refuses what it can't read instead of guessing", () => {
    expect(unitCodeOf("Stunde")).toBeUndefined();
    expect(unitCodeOf("constructor")).toBeUndefined();
    expect(unitCodeOf("")).toBeUndefined();
    expect(isUnitCode("hur")).toBe(false);
  });

  it("lists the units the blocks use", () => {
    for (const code of [
      "C62",
      "HUR",
      "DAY",
      "WEE",
      "MON",
      "ANN",
      "KGM",
      "MTR",
      "LTR",
    ]) {
      expect(Object.hasOwn(UNECE_REC20, code)).toBe(true);
    }
  });
});
