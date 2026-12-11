import { describe, expect, it } from "vitest";

import { llmsTxt } from "../../../src/blocks/content/llms-txt.ts";

describe("llmsTxt", () => {
  it("writes the title, summary, sections and Optional last", () => {
    expect(
      llmsTxt({
        title: "Site",
        summary: "What the site\nis about.",
        details: "Plain text.",
        sections: [
          {
            title: "Docs",
            links: [
              {
                title: "Start [here]",
                url: "https://site.example/start.md",
                description: "The first page",
              },
            ],
          },
        ],
        optional: [{ title: "Blog", url: "https://site.example/blog.md" }],
      }),
    ).toBe(
      [
        "# Site",
        "",
        "> What the site is about.",
        "",
        "Plain text.",
        "",
        "## Docs",
        "",
        String.raw`- [Start \[here\]](https://site.example/start.md): The first page`,
        "",
        "## Optional",
        "",
        "- [Blog](https://site.example/blog.md)",
        "",
      ].join("\n"),
    );
  });

  it("refuses headings in the details", () => {
    expect(() => llmsTxt({ title: "Site", details: "## Mine" })).toThrow(
      /no headings/,
    );
  });
});
