import { describe, expect, it } from "vitest";

import { tagSlug } from "../../src/core/slug.ts";

describe("tagSlug", () => {
  it.each([
    ["Café Noir", "cafe-noir"],
    ["Café noir", "cafe-noir"],
    ["Ｎｏｉｒ ﬁle", "noir-file"],
    ["Straße", "strasse"],
    ["Øresund Łódź", "oresund-lodz"],
    ["Ærø Œuvre", "aero-oeuvre"],
    ["  --Hello,   World!--  ", "hello-world"],
    ["Ünïcödé ① ²", "unicode-1-2"],
    ["日本", ""],
  ])("turns %j into %j", (name, slug) => {
    expect(tagSlug(name)).toBe(slug);
  });
});
