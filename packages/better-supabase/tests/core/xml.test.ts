import { describe, expect, it } from "vitest";

import { el, MAX_XML_LENGTH, parseXml } from "../../src/core/xml.ts";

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

describe("parseXml", () => {
  it("drops prefixes, keeps values as text and reads attributes", async () => {
    expect(
      await parseXml('<a:Doc><a:Id x="1">007</a:Id></a:Doc>', "t"),
    ).toEqual({ Doc: { Id: { "#text": "007", "@x": "1" } } });
  });

  it.each([
    '<!DOCTYPE a [<!ENTITY x "y">]><a>&x;</a>',
    '<!doctype a SYSTEM "https://example.com/a.dtd"><a/>',
    '<a/><!ENTITY x SYSTEM "file:///etc/passwd">',
  ])("refuses a declaration: %s", async (xml) => {
    await expect(parseXml(xml, "t")).rejects.toThrow(
      "t: the document has a document type declaration",
    );
  });

  it("refuses a document over the limit", async () => {
    await expect(parseXml(" ".repeat(MAX_XML_LENGTH + 1), "t")).rejects.toThrow(
      `longer than ${MAX_XML_LENGTH} characters`,
    );
  });
});
