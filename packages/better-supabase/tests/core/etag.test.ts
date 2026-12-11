import { describe, expect, it } from "vitest";

import { etagMatches, strongEtag } from "../../src/core/etag.ts";

describe("entity tags", () => {
  it("hashes a body into a quoted strong tag", async () => {
    const tag = await strongEtag('{"id":1}');

    expect(tag).toMatch(/^"[\w-]{43}"$/);
    expect(await strongEtag('{"id":1}')).toBe(tag);
    expect(await strongEtag('{"id":2}')).not.toBe(tag);
  });

  it("compares weakly for If-None-Match and strongly for If-Match", () => {
    expect(etagMatches('"a", "b"', '"b"', "strong")).toBe(true);
    expect(etagMatches('W/"b"', '"b"', "weak")).toBe(true);
    expect(etagMatches('W/"b"', '"b"', "strong")).toBe(false);
    expect(etagMatches('"c"', '"b"', "weak")).toBe(false);
    expect(etagMatches("*", '"b"', "strong")).toBe(true);
  });
});
