import { describe, expect, it } from "vitest";

import { jcs } from "../../src/core/jcs.ts";

describe("jcs", () => {
  it("serializes the RFC 8785 number examples as ECMAScript does", () => {
    expect(
      jcs([
        0, -0, 1e21, 1e20, 1e-7, 0.000001, 333_333_333.3333333, 4.5, 2e-3,
        0.00000123, 1e23,
      ]),
    ).toBe(
      "[0,0,1e+21,100000000000000000000,1e-7,0.000001,333333333.3333333,4.5,0.002,0.00000123,1e+23]",
    );
  });

  it("sorts keys by UTF-16 code units, integer-like keys included", () => {
    expect(
      jcs({
        "€": "Euro Sign",
        "\r": "Carriage Return",
        דּ: "Hebrew Letter Dalet With Dagesh",
        "1": "One",
        "😀": "Emoji: Grinning Face",
        "\u0080": "Control",
        ö: "Latin Small Letter O With Diaeresis",
      }),
    ).toBe(
      '{"\\r":"Carriage Return","1":"One","\u0080":"Control","ö":"Latin Small Letter O With Diaeresis","€":"Euro Sign","😀":"Emoji: Grinning Face","דּ":"Hebrew Letter Dalet With Dagesh"}',
    );
  });

  it("escapes strings as JSON.stringify does and sorts nested objects", () => {
    expect(jcs({ b: [{ z: 1, a: "x\ty" }], a: null, c: undefined })).toBe(
      '{"a":null,"b":[{"a":"x\\ty","z":1}]}',
    );
  });

  it("rejects numbers JSON can't hold", () => {
    expect(() => jcs(Number.NaN)).toThrow(TypeError);
    expect(() => jcs({ a: Number.POSITIVE_INFINITY })).toThrow(TypeError);
  });

  it("writes a value with toJSON as JSON.stringify does", () => {
    const at = new Date(0);
    const instant = Temporal.Instant.fromEpochMilliseconds(1000);

    expect(jcs({ a: at, b: instant })).toBe(
      '{"a":"1970-01-01T00:00:00.000Z","b":"1970-01-01T00:00:01Z"}',
    );
    expect(jcs({ a: new Date(0) })).not.toBe(jcs({ a: new Date(1) }));
  });

  it("rejects objects that are not plain, which JSON would write as {}", () => {
    expect(() => jcs(new Map([["a", 1]]))).toThrow(TypeError);
    expect(() => jcs({ a: new Set([1]) })).toThrow(TypeError);
  });
});
