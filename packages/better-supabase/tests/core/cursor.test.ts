import { describe, expect, it } from "vitest";

import {
  decodePageCursor,
  encodePageCursor,
  pageCursorKeys,
} from "../../src/core/cursor.ts";

describe("encodePageCursor", () => {
  it("is base64url without padding of the JSON keys", () => {
    const cursor = encodePageCursor(["2026-01-01", "id/1+é"]);

    expect(cursor).toMatch(/^[A-Za-z0-9_-]+$/);
    expect(cursor).not.toContain("2026");
  });

  it("round-trips through decodePageCursor", () => {
    const keys = ["Acme, Inc.", "c1", ""];

    expect(decodePageCursor(encodePageCursor(keys))).toEqual({
      ok: true,
      data: keys,
      error: null,
    });
  });
});

describe("decodePageCursor", () => {
  it.each([
    ["not base64", "not a cursor!"],
    ["not JSON", "bm90IGpzb24"],
    ["an object", "eyJhIjoxfQ"],
    ["a list with a number", "WzFd"],
  ])("refuses %s with invalid_input", (_name, cursor) => {
    const result = decodePageCursor(cursor);

    expect(result.ok).toBe(false);
    expect(result.error).toMatchObject({
      kind: "invalid_input",
      hint: "CURSOR_INVALID",
    });
  });
});

describe("pageCursorKeys", () => {
  it("sends no keys for the first page", () => {
    expect(pageCursorKeys(undefined)).toEqual({
      ok: true,
      data: undefined,
      error: null,
    });
  });

  it("decodes a cursor", () => {
    expect(pageCursorKeys(encodePageCursor(["a", "b"])).ok).toBe(true);
  });
});
