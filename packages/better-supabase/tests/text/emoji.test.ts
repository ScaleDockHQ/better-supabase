import { describe, expect, it } from "vitest";

import { RGI_EMOJI_TABLE } from "../../src/text/emoji-data.ts";
import { isRgiEmoji, normalizeEmoji } from "../../src/text/emoji.ts";

describe("normalizeEmoji", () => {
  it("returns the fully qualified form of an RGI emoji", () => {
    expect(normalizeEmoji("❤")).toBe("❤️");
    expect(normalizeEmoji("#⃣")).toBe("#️⃣");
    expect(normalizeEmoji(" \u{1F44D}\u{1F3FD} ")).toBe("\u{1F44D}\u{1F3FD}");
    expect(
      normalizeEmoji("\u{1F469}\u{1F3FD}‍\u{1F91D}‍\u{1F468}\u{1F3FF}"),
    ).toBe("\u{1F469}\u{1F3FD}‍\u{1F91D}‍\u{1F468}\u{1F3FF}");
  });

  it("keeps a shortcode and refuses text, two emoji and stray tones", () => {
    expect(normalizeEmoji(":party_parrot:")).toBe(":party_parrot:");
    expect(normalizeEmoji("lol")).toBeUndefined();
    expect(normalizeEmoji("\u{1F44D}\u{1F44D}")).toBeUndefined();
    expect(normalizeEmoji("\u{1F44D}%")).toBeUndefined();
    expect(normalizeEmoji("\u{1F3FD}")).toBe("\u{1F3FD}");
  });

  it("agrees with this runtime's RGI_Emoji for every table entry", () => {
    const rgi = /^\p{RGI_Emoji}$/v;
    const tones = ["\u{1F3FB}", "\u{1F3FF}"];

    const samples = RGI_EMOJI_TABLE.split(" ").flatMap((entry) =>
      entry.includes("%")
        ? tones.map((tone) => entry.replaceAll("%", tone))
        : [entry],
    );

    expect(samples.filter((sample) => !isRgiEmoji(sample))).toEqual([]);

    // Node may follow an older Unicode release than the table.
    const known = samples.filter((sample) => rgi.test(sample));

    expect(known.length).toBeGreaterThan(2500);
    expect(
      known.filter(
        (sample) => normalizeEmoji(sample.replaceAll("\uFE0F", "")) !== sample,
      ),
    ).toEqual([]);
  });
});
