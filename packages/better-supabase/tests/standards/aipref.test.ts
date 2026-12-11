import { describe, expect, it } from "vitest";

import { contentUsageOf } from "../../src/blocks/knowledge/content-usage.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`IETF aipref (${SPEC_PINS.aiprefVocab}, ${SPEC_PINS.aiprefAttach})`, () => {
  it("reads the Content-Usage header and never turns unknown into allowed", () => {
    expect(contentUsageOf({ "Content-Usage": "train-ai=n" })).toMatchObject({
      "train-ai": "disallowed",
      search: "unknown",
    });
    expect(contentUsageOf({})).toEqual({
      "train-ai": "unknown",
      "ai-use": "unknown",
      search: "unknown",
    });
  });

  it("lets the most restrictive of header and robots.txt win", () => {
    expect(
      contentUsageOf(
        { "Content-Usage": "ai-use=y" },
        {
          text: "User-Agent: *\nContent-Usage: ai-use=n\n",
          path: "/a",
          productToken: "bot",
        },
      )["ai-use"],
    ).toBe("disallowed");
  });
});
