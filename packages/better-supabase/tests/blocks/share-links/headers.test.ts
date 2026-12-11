import { describe, expect, it } from "vitest";

import {
  shareLinkHeaders,
  withShareLinkHeaders,
} from "../../../src/blocks/share-links/headers.ts";

describe("shareLinkHeaders", () => {
  it("keeps the shared page out of referrers, caches and search", () => {
    expect(shareLinkHeaders()).toEqual({
      "Referrer-Policy": "no-referrer",
      "Cache-Control": "private, no-store",
      "X-Robots-Tag": "noindex, nofollow",
    });
  });

  it("replaces the caching headers of a response and keeps the rest", async () => {
    const response = withShareLinkHeaders(
      new Response("file", {
        status: 200,
        headers: { "Cache-Control": "public, max-age=600", "X-Kind": "pdf" },
      }),
    );

    expect(response.headers.get("cache-control")).toBe("private, no-store");
    expect(response.headers.get("referrer-policy")).toBe("no-referrer");
    expect(response.headers.get("x-kind")).toBe("pdf");
    expect(await response.text()).toBe("file");
  });
});
