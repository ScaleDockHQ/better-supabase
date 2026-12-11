import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { contentDisposition } from "../../src/server/content-disposition.ts";

describe(`RFC 6266 Content-Disposition (${SPEC_PINS.rfc6266})`, () => {
  it("sends an ASCII filename and a UTF-8 filename* (RFC 8187)", () => {
    const value = contentDisposition("résumé (1).pdf");

    expect(value.startsWith("attachment;")).toBe(true);
    expect(value).toContain('filename="r_sum_ (1).pdf"');
    expect(value).toContain("filename*=UTF-8''r%C3%A9sum%C3%A9%20%281%29.pdf");
  });

  it("keeps control characters out of the header", () => {
    expect(contentDisposition("a\r\nSet-Cookie: x.txt")).not.toMatch(/[\r\n]/);
  });
});
