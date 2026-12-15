import { describe, expect, it } from "vitest";

import { acceptMatch } from "../../src/core/accept.ts";

describe("acceptMatch", () => {
  it.each([
    ["text/markdown", 1, 3],
    ["Text/Markdown;q=0.5", 0.5, 3],
    ["text/*;q=0.4, */*;q=0.1", 0.4, 2],
    ["*/*", 1, 1],
    ["*/*, text/markdown;q=0", 0, 3],
    ["text/markdown;variant=GFM;q=0.7", 0.7, 3],
    ["text/markdown;q=2", 0, 3],
    ["text/html", 0, 0],
    ["", 0, 0],
  ])("reads %s", (accept, quality, specificity) => {
    expect(acceptMatch(accept, "text/markdown")).toEqual({
      quality,
      specificity,
    });
  });
});
