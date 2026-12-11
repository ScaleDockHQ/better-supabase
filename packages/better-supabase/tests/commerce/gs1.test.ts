import { describe, expect, it } from "vitest";

import {
  gs1CheckDigit,
  gs1DigitalLink,
  isGln,
  isSscc,
  parseGtin,
} from "../../src/commerce/gs1.ts";

describe("GS1 keys", () => {
  it("counts the mod-10 check digit", () => {
    expect(gs1CheckDigit("400638133393")).toBe(1);
    expect(gs1CheckDigit("950600013435")).toBe(2);
    expect(() => gs1CheckDigit("12a")).toThrow(TypeError);
  });

  it("reads every GTIN length as GTIN-14 and refuses a typo", () => {
    expect(parseGtin("4006381333931")).toBe("04006381333931");
    expect(parseGtin("9506000134352")).toBe("09506000134352");
    expect(parseGtin("96385074")).toBe("00000096385074");
    expect(parseGtin("0 12345 67890 5")).toBe("00012345678905");
    expect(parseGtin("4006381333932")).toBeUndefined();
    expect(parseGtin("12345")).toBeUndefined();
    expect(parseGtin("40063813339a1")).toBeUndefined();
  });

  it("checks a GLN and an SSCC", () => {
    expect(isGln("5790000435975")).toBe(true);
    expect(isGln("5790000435976")).toBe(false);
    expect(isGln("579000043597")).toBe(false);
    expect(isSscc("106141411234567897")).toBe(true);
    expect(isSscc("106141411234567898")).toBe(false);
  });
});

describe("gs1DigitalLink", () => {
  it("writes the GTIN, lot, serial and expiry", () => {
    expect(
      gs1DigitalLink({
        gtin: "9506000134352",
        lot: "ABC/1",
        serial: "12345",
        expiry: Temporal.PlainDate.from("2027-12-31"),
      }),
    ).toBe(
      "https://id.gs1.org/01/09506000134352/10/ABC%2F1/21/12345?17=271231",
    );
    expect(
      gs1DigitalLink({ gtin: "96385074", domain: "https://example.com/" }),
    ).toBe("https://example.com/01/00000096385074");
  });

  it("refuses an invalid GTIN or lot", () => {
    expect(() => gs1DigitalLink({ gtin: "9506000134353" })).toThrow(
      /not a valid GTIN/,
    );
    expect(() =>
      gs1DigitalLink({ gtin: "9506000134352", lot: "x".repeat(21) }),
    ).toThrow(/character set 82/);
    expect(() =>
      gs1DigitalLink({ gtin: "9506000134352", serial: "é" }),
    ).toThrow(/character set 82/);
  });
});
