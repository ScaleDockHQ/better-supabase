import { describe, expect, it } from "vitest";

import { contentUsageOf } from "../../../src/blocks/knowledge/index.ts";

const header = (value: string) => contentUsageOf({ "Content-Usage": value });

describe("contentUsageOf", () => {
  it("reads y and n Tokens and leaves the rest unknown", () => {
    expect(header("train-ai=n, search=y")).toEqual({
      "train-ai": "disallowed",
      "ai-use": "unknown",
      search: "allowed",
    });
    expect(header("ai-use=y;reason=x")).toMatchObject({ "ai-use": "allowed" });
    expect(
      contentUsageOf(new Headers({ "content-usage": "ai-use=n" })),
    ).toMatchObject({ "ai-use": "disallowed" });
    expect(contentUsageOf({})).toEqual({
      "train-ai": "unknown",
      "ai-use": "unknown",
      search: "unknown",
    });
  });

  it.each([
    "ai-use",
    'ai-use="n"',
    "ai-use=no",
    "ai-use=?0",
    "ai-use=1",
    "ai-use=(y n)",
    "bots=n, train-genai=n, tdm=n",
  ])("treats %s as unknown", (value) => {
    expect(header(value)["ai-use"]).toBe("unknown");
  });

  it("lets the last duplicate win", () => {
    expect(header("ai-use=y, ai-use")["ai-use"]).toBe("unknown");
    expect(header("ai-use;x=1, ai-use=n")["ai-use"]).toBe("disallowed");
  });

  it.each([
    "AI-USE=n",
    "ai-use=n,",
    "ai-use = n",
    "ai-use=n search=y",
    'ai-use=n, x="open',
    "ai-use=n, x=(y",
    "x".repeat(20_000),
  ])("fails whole on the bad syntax %s", (value) => {
    expect(header(value)["ai-use"]).toBe("unknown");
  });

  it("selects the robots.txt group, the longest rule and combines restrictively", () => {
    const text = [
      "# preferences",
      "User-Agent: *",
      "Allow: /",
      "Disallow: /never/",
      "Content-Usage: train-ai=n",
      "Content-Usage: /ai-ok/ train-ai=y",
      "Content-Usage: /same/ ai-use=y",
      "Content-Usage: /same/ ai-use=n",
      "",
      "User-Agent: ExampleBot",
      "Allow: /",
      "Content-Usage: train-ai=y",
    ].join("\n");

    const robots = (path: string, productToken = "OtherBot") =>
      contentUsageOf({}, { text, path, productToken })["train-ai"];

    expect(robots("/test")).toBe("disallowed");
    expect(robots("/ai-ok/test")).toBe("allowed");
    expect(robots("/never/test")).toBe("unknown");
    expect(robots("/test", "examplebot")).toBe("allowed");
    expect(
      contentUsageOf({}, { text, path: "/same/x", productToken: "OtherBot" })[
        "ai-use"
      ],
    ).toBe("disallowed");
    expect(
      contentUsageOf(
        { "content-usage": "train-ai=n" },
        { text, path: "/test", productToken: "ExampleBot" },
      )["train-ai"],
    ).toBe("disallowed");
  });

  it("matches * and $ in rule paths and ignores rules outside groups", () => {
    const text = [
      "Content-Usage: ai-use=n",
      "User-Agent: *",
      "Content-Usage: /*.pdf$ ai-use=n",
      "Content-Usage: ai-use=y",
    ].join("\r\n");

    const of = (path: string) =>
      contentUsageOf({}, { text, path, productToken: "Bot" })["ai-use"];

    expect(of("/a/b.pdf")).toBe("disallowed");
    expect(of("/a/b.pdf?x")).toBe("allowed");
    expect(of("/page")).toBe("allowed");
  });

  it("keeps a named group with no rules from falling back to *", () => {
    const text = "User-Agent: *\nContent-Usage: ai-use=n\n\nUser-Agent: Bot\n";

    expect(
      contentUsageOf({}, { text, path: "/", productToken: "bot" })["ai-use"],
    ).toBe("unknown");
  });
});
