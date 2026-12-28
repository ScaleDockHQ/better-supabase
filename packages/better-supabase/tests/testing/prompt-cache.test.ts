import { describe, expect, it } from "vitest";

import {
  expectCacheReuse,
  expectStablePromptPrefix,
  promptPrefixDifference,
} from "../../src/testing/prompt-cache.ts";

const step = (read: number, write: number) => ({
  usage: {
    inputTokens: read + write + 10,
    outputTokens: 5,
    inputTokenDetails: { cacheReadTokens: read, cacheWriteTokens: write },
  },
});

describe("expectCacheReuse", () => {
  it("passes when each call reads what the call before left", () => {
    expect(() => {
      expectCacheReuse([step(0, 2000), step(2000, 300), step(2300, 120)]);
    }).not.toThrow();
  });

  it("fails when step 2 misses what step 1 wrote", () => {
    expect(() => {
      expectCacheReuse([step(0, 2000), step(0, 2300)]);
    }).toThrow(/call 2 read 0 cached tokens, but call 1 left 2000/u);
  });

  it("fails when the first call never touched the cache", () => {
    expect(() => {
      expectCacheReuse([step(0, 0), step(0, 0)]);
    }).toThrow(/wrote nothing to the prompt cache/u);
  });

  it("needs two calls and takes a ratio", () => {
    expect(() => {
      expectCacheReuse([step(0, 2000)]);
    }).toThrow(/at least two/u);
    expect(() => {
      expectCacheReuse([step(0, 2000), step(1900, 400)], { ratio: 0.9 });
    }).not.toThrow();
  });
});

describe("expectStablePromptPrefix", () => {
  const first = [
    { role: "system", content: "Rules." },
    { role: "user", content: "Hello" },
  ];

  it("passes when the later prompt starts with the earlier one", () => {
    expect(
      promptPrefixDifference(first, [
        ...first,
        { role: "assistant", content: "Hi" },
      ]),
    ).toBeUndefined();
  });

  it("reports a reordered key, which changes the bytes", () => {
    const reordered = [{ content: "Rules.", role: "system" }, first[1]];

    expect(promptPrefixDifference(first, reordered)).toMatchObject({
      index: 0,
    });
    expect(() => {
      expectStablePromptPrefix(first, reordered);
    }).toThrow(/changed at entry 0/u);
  });

  it("reports a prompt that lost an entry", () => {
    expect(promptPrefixDifference(first, first.slice(0, 1))).toEqual({
      index: 1,
      before: JSON.stringify(first[1]),
      after: undefined,
    });
  });
});
