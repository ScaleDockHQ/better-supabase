import { describe, expect, it } from "vitest";

import { el } from "../../src/core/xml.ts";

describe("el", () => {
  it("writes text and attributes escaped", () => {
    expect(el("cbc:Note", "a & b", { lang: "en" })).toBe(
      '<cbc:Note lang="en">a &amp; b</cbc:Note>',
    );
  });

  it("writes nothing for empty text, which Peppol forbids (R008)", () => {
    expect(el("cbc:Note", "")).toBe("");
    expect(el("cbc:Note", "\u0000")).toBe("");
    expect(el("cac:Party", [el("cbc:Name", "")])).toBe("");
  });
});
