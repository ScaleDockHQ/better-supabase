import { describe, expect, it } from "vitest";

import { jcs } from "../../src/core/jcs.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`RFC 8785 JCS (${SPEC_PINS.rfc8785})`, () => {
  it("sorts properties by their UTF-16 code units (3.2.3)", () => {
    const value = Object.fromEntries(
      ["€", "\r", "דּ", "1", "😀", "\u0080", "ö"].map((key) => [key, 0]),
    );

    expect(Object.keys(JSON.parse(jcs(value)) as object)).toEqual([
      "1",
      "\r",
      "\u0080",
      "ö",
      "€",
      "😀",
      "דּ",
    ]);
    expect(jcs(value).startsWith('{"\\r":0,"1":0')).toBe(true);
  });

  it("writes numbers the ECMAScript way and strings with minimal escapes", () => {
    expect(jcs([1e30, 4.5, 0.002, -0, 1e-27])).toBe(
      "[1e+30,4.5,0.002,0,1e-27]",
    );
    expect(jcs("€\n\u001F")).toBe('"€\\n\\u001f"');
  });
});
