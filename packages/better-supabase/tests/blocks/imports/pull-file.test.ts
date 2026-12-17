import { describe, expect, it, vi } from "vitest";

import { pullFile } from "../../../src/blocks/imports/pull-file.ts";

describe("pullFile", () => {
  it("fetches with and without headers and parses items", async () => {
    const customFetch = vi
      .fn()
      .mockResolvedValueOnce(
        new Response("a,b\n1,2", { status: 200, headers: { etag: '"e1"' } }),
      )
      .mockResolvedValueOnce(
        new Response("a,b\n1,2", { status: 200, headers: { etag: '"e1"' } }),
      );

    const res1 = await pullFile({
      url: "https://example.com/feed.csv",
      fetch: customFetch,
      parse: (text) => [{ key: text.slice(0, 1), data: { raw: text } }],
    });

    expect(res1.etag).toBe('"e1"');
    expect(res1.items).toHaveLength(1);

    const res2 = await pullFile({
      url: "https://example.com/feed.csv",
      headers: { authorization: "Bearer t" },
      fetch: customFetch,
      parse: async () => [],
    });

    expect(res2.items).toEqual([]);
    expect(customFetch).toHaveBeenCalledWith("https://example.com/feed.csv", {
      headers: { authorization: "Bearer t" },
    });
  });

  it("throws when the response is not ok", async () => {
    const customFetch = vi
      .fn()
      .mockResolvedValue(
        new Response("nope", { status: 404, statusText: "Not Found" }),
      );

    await expect(
      pullFile({
        url: "https://example.com/missing.csv",
        fetch: customFetch,
        parse: () => [],
      }),
    ).rejects.toThrow("pullFile failed");
  });
});
