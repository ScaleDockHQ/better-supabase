import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { EMOJI_UNICODE_VERSION } from "../../src/text/emoji-data.ts";
import { isRgiEmoji } from "../../src/text/emoji.ts";

describe(`Unicode emoji ${SPEC_PINS.unicodeEmoji}`, () => {
  it("reads the pinned emoji data", () => {
    expect(EMOJI_UNICODE_VERSION).toBe(`${SPEC_PINS.unicodeEmoji}.0`);
  });

  it("accepts RGI sequences and refuses other text", () => {
    expect(isRgiEmoji("\u{1F44D}")).toBe(true);
    expect(isRgiEmoji("\u{1F44D}\u{1F3FD}")).toBe(true);
    expect(isRgiEmoji("\u{1F468}‍\u{1F469}‍\u{1F467}")).toBe(true);
    expect(isRgiEmoji("a")).toBe(false);
    expect(isRgiEmoji("\u{1F44D}\u{1F44D}")).toBe(false);
  });
});
