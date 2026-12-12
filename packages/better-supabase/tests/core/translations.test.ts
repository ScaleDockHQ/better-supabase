import { describe, expect, it } from "vitest";

import {
  exportTranslations,
  importTranslations,
  isLocaleTag,
  localeChain,
  translate,
  translationColumns,
} from "../../src/core/translations.ts";

describe("localeChain", () => {
  it("lists the tag, its parents and the fallbacks without repeats", () => {
    expect(localeChain("nl-BE", ["en-GB", "nl"])).toEqual([
      "nl-BE",
      "nl",
      "en-GB",
      "en",
    ]);
  });

  it("skips missing and malformed tags and compares without case", () => {
    expect(localeChain(undefined, ["EN", "en", "x y"])).toEqual(["EN"]);
    expect(localeChain(null)).toEqual([]);
  });
});

describe("translate", () => {
  const value = { en: "Chair", "nl-BE": "Stoel", de: "  " };

  it("reads the locale, then its parent, then the fallback", () => {
    expect(translate(value, "nl-BE")).toBe("Stoel");
    expect(translate({ nl: "Stoel" }, "nl-BE")).toBe("Stoel");
    expect(translate(value, "fr", ["en"])).toBe("Chair");
  });

  it("treats a blank text as missing and a miss as undefined", () => {
    expect(translate(value, "de", ["en"])).toBe("Chair");
    expect(translate(value, "de")).toBeUndefined();
    expect(translate(null, "en")).toBeUndefined();
    expect(translate(undefined, "en")).toBeUndefined();
  });

  it("matches keys without case", () => {
    expect(translate({ "NL-be": "Stoel" }, "nl-BE")).toBe("Stoel");
  });
});

describe("import and export columns", () => {
  it("names the columns and spreads a value per locale", () => {
    expect(translationColumns("name", ["en", "nl"])).toEqual([
      "name:en",
      "name:nl",
    ]);
    expect(exportTranslations("name", { en: "Chair" }, ["en", "nl"])).toEqual({
      "name:en": "Chair",
      "name:nl": "",
    });
    expect(exportTranslations("name", null, ["en"])).toEqual({ "name:en": "" });
  });

  it("gathers the locale cells of a row and skips blanks", () => {
    expect(
      importTranslations("name", {
        sku: "A1",
        "name:en": "Chair",
        "name:nl": "  ",
        "name:not a tag": "x",
        "name:nl-BE": "Stoel",
        "name:fr": 5,
      }),
    ).toEqual({
      value: { en: "Chair", "nl-BE": "Stoel" },
      rest: { sku: "A1" },
      rejected: ["name:not a tag"],
    });
  });

  it("returns no value for a row without the column", () => {
    expect(importTranslations("name", { sku: "A1" }).value).toBeUndefined();
  });

  it("checks tag shapes", () => {
    expect(isLocaleTag("nl-BE")).toBe(true);
    expect(isLocaleTag("1")).toBe(false);
  });
});
