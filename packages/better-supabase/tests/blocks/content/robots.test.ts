import { describe, expect, it } from "vitest";

import {
  contentUsageHeader,
  robotsPath,
  robotsTxt,
} from "../../../src/blocks/content/robots.ts";

describe("robotsTxt", () => {
  it("writes rules and sitemap lines", () => {
    expect(
      robotsTxt({
        disallow: ["/admin"],
        sitemaps: ["https://site.example/sitemap.xml"],
      }),
    ).toBe(
      "User-agent: *\nDisallow: /admin\n\nSitemap: https://site.example/sitemap.xml\n",
    );
    expect(robotsTxt()).toBe("User-agent: *\nDisallow:\n");
  });

  it("writes one group per agent list with its Content-Usage rules", () => {
    expect(
      robotsTxt({
        groups: [
          { userAgents: ["GPTBot", "CCBot"], disallow: ["/"] },
          {
            userAgents: ["*"],
            allow: ["/docs/"],
            disallow: ["/private"],
            contentUsage: [
              { path: "/", usage: { "train-ai": "n" } },
              { path: "/open/", usage: { "train-ai": "y", search: "y" } },
            ],
          },
        ],
      }),
    ).toBe(
      [
        "User-agent: GPTBot",
        "User-agent: CCBot",
        "Disallow: /",
        "",
        "User-agent: *",
        "Allow: /docs/",
        "Disallow: /private",
        "Content-Usage: / train-ai=n",
        "Content-Usage: /open/ train-ai=y, search=y",
        "",
      ].join("\n"),
    );
    expect(robotsTxt({ contentUsage: { "ai-use": "n" } })).toBe(
      "User-agent: *\nDisallow:\nContent-Usage: ai-use=n\n",
    );
  });

  it("percent-encodes paths and refuses a bad agent", () => {
    expect(robotsPath("/café menu/*.pdf$")).toBe("/caf%C3%A9%20menu/*.pdf$");
    expect(robotsPath("/a%2fb\n")).toBe("/a%2Fb%0A");
    expect(() => robotsPath("admin")).toThrow(/starts with/);
    expect(() =>
      robotsTxt({ groups: [{ userAgents: ["Bad Bot\nAllow: /"] }] }),
    ).toThrow(/product token/);
  });
});

describe("contentUsageHeader", () => {
  it("writes a Structured Fields Dictionary in vocabulary order", () => {
    expect(contentUsageHeader({ search: "y", "train-ai": "n" })).toBe(
      "train-ai=n, search=y",
    );
    expect(contentUsageHeader({})).toBe("");
  });
});
