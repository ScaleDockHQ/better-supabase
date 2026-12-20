import { afterEach, describe, expect, it, vi } from "vitest";

import { pageDocument } from "../../src/core/page-document.ts";

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("pageDocument", () => {
  it("is undefined outside a browser and for a document-like value", () => {
    expect(pageDocument()).toBeUndefined();

    vi.stubGlobal("document", { visibilityState: "visible" });

    expect(pageDocument()).toBeUndefined();
  });

  it("returns the page's document", () => {
    const doc = Object.assign(new EventTarget(), {
      visibilityState: "visible",
    });

    vi.stubGlobal("document", doc);

    expect(pageDocument()).toBe(doc);
  });
});
