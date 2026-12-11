import { describe, expect, it } from "vitest";

import { contentDisposition } from "../../src/server/csv/index.ts";

describe("contentDisposition", () => {
  it("names the file in ASCII and in UTF-8 per RFC 6266 and RFC 8187", () => {
    expect(contentDisposition('Café "plan" (v2).pdf')).toBe(
      `attachment; filename="Caf_ _plan_ (v2).pdf"; filename*=UTF-8''Caf%C3%A9%20%22plan%22%20%28v2%29.pdf`,
    );
  });

  it("shows the file inline on request", () => {
    expect(contentDisposition("a.png", { inline: true })).toBe(
      `inline; filename="a.png"; filename*=UTF-8''a.png`,
    );
  });

  it("keeps line breaks and unpaired surrogates out of the header", () => {
    const value = contentDisposition("a\r\nSet-Cookie: x\uD800.txt");

    expect(value).not.toMatch(/[\r\n]/);
    expect(value).toContain("%EF%BF%BD");
  });
});
