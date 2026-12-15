import { describe, expect, it } from "vitest";

import {
  markdownAlternateHeaders,
  markdownResponse,
  prefersMarkdown,
} from "../../../src/blocks/content/markdown.ts";

const PAGE = "https://site.example/blog/hello";
const TWIN = `${PAGE}.md`;
const URLS = { pageUrl: PAGE, markdownUrl: TWIN };

const asking = (accept?: string): Request =>
  new Request(PAGE, accept === undefined ? {} : { headers: { accept } });

describe("prefersMarkdown", () => {
  it.each([
    ["text/markdown", true],
    ["text/markdown, text/html;q=0.9", true],
    ["text/markdown, */*", true],
    ["text/html, text/markdown", false],
    ["text/markdown;q=0.5, text/html", false],
    ["text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", false],
    ["*/*", false],
    ["*/*, text/html;q=0.5", false],
    ["text/markdown;q=0", false],
  ])("answers %s with %s", (accept, expected) => {
    expect(prefersMarkdown(asking(accept))).toBe(expected);
  });

  it("gives a request without Accept the HTML page", () => {
    expect(prefersMarkdown(asking())).toBe(false);
  });
});

describe("markdownResponse", () => {
  it("serves the twin on the page's URL as a negotiated answer", async () => {
    const response = await markdownResponse(
      asking("text/markdown"),
      "# Hello\n",
      URLS,
    );

    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe(
      "text/markdown; charset=utf-8",
    );
    expect(response.headers.get("vary")).toBe("Accept");
    expect(response.headers.get("content-location")).toBe(TWIN);
    expect(response.headers.get("link")).toBe(`<${PAGE}>; rel="canonical"`);
    expect(response.headers.get("cache-control")).toBe(
      "public, max-age=300, stale-while-revalidate=86400",
    );
    await expect(response.text()).resolves.toBe("# Hello\n");
  });

  it("serves the twin's own URL without Vary, behind a proxy too", async () => {
    const response = await markdownResponse(
      new Request("http://127.0.0.1:3000/blog/hello.md"),
      "# Hello\n",
      { ...URLS, cacheControl: "private, no-store" },
    );

    expect(response.headers.get("vary")).toBeNull();
    expect(response.headers.get("content-location")).toBeNull();
    expect(response.headers.get("cache-control")).toBe("private, no-store");
  });

  it("revalidates with the ETag, answers HEAD and refuses POST", async () => {
    const head = await markdownResponse(
      new Request(TWIN, { method: "HEAD" }),
      "# Hello\n",
      URLS,
    );

    const etag = head.headers.get("etag") ?? "";

    const again = await markdownResponse(
      new Request(TWIN, { headers: { "if-none-match": etag } }),
      "# Hello\n",
      URLS,
    );

    const post = await markdownResponse(
      new Request(TWIN, { method: "POST" }),
      "# Hello\n",
      URLS,
    );

    await expect(head.text()).resolves.toBe("");
    expect(head.headers.get("content-type")).toContain("text/markdown");
    expect(again.status).toBe(304);
    expect(post.status).toBe(405);
    expect(post.headers.get("allow")).toBe("GET, HEAD");
  });

  it("refuses a relative URL", async () => {
    await expect(
      markdownResponse(asking(), "", { ...URLS, markdownUrl: "/hello.md" }),
    ).rejects.toThrow(TypeError);
  });
});

describe("markdownAlternateHeaders", () => {
  it("names the twin on the HTML page", () => {
    expect(markdownAlternateHeaders(TWIN)).toEqual({
      vary: "Accept",
      link: `<${TWIN}>; rel="alternate"; type="text/markdown"`,
    });
  });
});
