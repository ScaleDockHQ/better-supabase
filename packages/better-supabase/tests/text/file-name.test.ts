import { describe, expect, it } from "vitest";

import {
  codePoints,
  FILE_NAME_FORBIDDEN,
  FILE_NAME_MAX_LENGTH,
  normalizeFileName,
} from "../../src/text/file-name.ts";

const hintOf = (name: string): string | undefined => {
  const result = normalizeFileName(name);

  return result.ok ? undefined : result.error.hint;
};

describe("normalizeFileName", () => {
  it("returns the name in NFC", () => {
    const result = normalizeFileName("Café menu.pdf");

    expect(result.ok && result.data).toBe("Café menu.pdf");
  });

  it("refuses bidi controls and other format characters", () => {
    expect(hintOf("invoice‮fdp.exe")).toBe("FILE_NAME_INVALID_CHARACTER");
    expect(hintOf("a​b.txt")).toBe("FILE_NAME_INVALID_CHARACTER");
    expect(hintOf("a⁦b.txt")).toBe("FILE_NAME_INVALID_CHARACTER");
    expect(hintOf("line\nbreak.txt")).toBe("FILE_NAME_INVALID_CHARACTER");
    expect(hintOf("a‍b.txt")).toBe("FILE_NAME_INVALID_CHARACTER");
    expect(hintOf("bad\uD800.txt")).toBe("FILE_NAME_INVALID_CHARACTER");
  });

  it("keeps a zero width joiner inside an emoji and a subdivision flag", () => {
    const family = "\u{1F468}‍\u{1F469}‍\u{1F467}.png";
    const rainbow = "\u{1F3F3}️‍\u{1F308}.png";

    const england =
      "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}.png";

    for (const name of [family, rainbow, england]) {
      const result = normalizeFileName(name);

      expect(result.ok && result.data).toBe(name);
    }
  });

  it("enforces the length limit in code points and refuses blank names", () => {
    expect(normalizeFileName("\u{1F600}".repeat(FILE_NAME_MAX_LENGTH)).ok).toBe(
      true,
    );
    expect(hintOf("a".repeat(FILE_NAME_MAX_LENGTH + 1))).toBe(
      "FILE_NAME_TOO_LONG",
    );
    expect(hintOf("   ")).toBe("FILE_NAME_EMPTY");
    expect(codePoints("a\u{1F600}b")).toBe(3);
  });

  it("covers every Cf code point of this runtime's Unicode data", () => {
    const listed = (point: number): boolean =>
      FILE_NAME_FORBIDDEN.some(([from, to]) => point >= from && point <= to);

    const missing: string[] = [];

    for (let point = 0; point <= 0x10_ff_ff; point += 1) {
      if (/\p{Cf}/u.test(String.fromCodePoint(point)) && !listed(point)) {
        missing.push(point.toString(16));
      }
    }

    expect(missing).toEqual([]);
  });
});
