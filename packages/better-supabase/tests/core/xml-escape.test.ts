import { describe, expect, it } from "vitest";

import { escapeXml } from "../../src/core/xml-escape.ts";

describe("escapeXml", () => {
  it("escapes the markup characters and keeps tab and line breaks", () => {
    expect(escapeXml(`a<b>&"c'\t\n\r`)).toBe(
      "a&lt;b&gt;&amp;&quot;c&apos;\t\n\r",
    );
  });

  it("drops every character XML 1.0 forbids and keeps paired surrogates", () => {
    expect(escapeXml("a\u0000b\u001Fc")).toBe("abc");
    expect(escapeXml("broken \uD83D emoji")).toBe("broken  emoji");
    expect(escapeXml("lone \uDE00 low")).toBe("lone  low");
    expect(escapeXml("x￾y￿z")).toBe("xyz");
    expect(escapeXml("ok \u{1F600}")).toBe("ok \u{1F600}");
  });
});
