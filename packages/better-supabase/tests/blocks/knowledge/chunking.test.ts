import { describe, expect, it } from "vitest";

import { chunk } from "../../../src/blocks/knowledge/chunking.ts";

describe("chunk position", () => {
  it("records offsets, the page and the heading above a chunk", () => {
    const text = "# Intro\nalpha beta\n\n## Rates\ngamma delta\fpage two text";
    const chunks = chunk(text, { size: 22, overlap: 0 });

    expect(chunks[0]?.position?.heading).toBe("Intro");
    expect(chunks.at(-1)?.position?.heading).toBe("Rates");
    expect(chunks[0]?.position?.page).toBe(1);

    const [second] = chunk("one\fpage two", { size: 8, overlap: 0 }).slice(-1);

    expect(second?.position?.page).toBe(2);
    expect(chunk("no pages")[0]?.position?.page).toBeUndefined();

    for (const c of chunks) {
      expect(text.slice(c.position?.start, c.position?.end)).toBe(c.content);
    }
  });
});

describe("chunk", () => {
  it("breaks at paragraphs, lines, sentences and words", () => {
    expect(chunk("")).toEqual([]);
    expect(chunk("short text")).toEqual([
      { content: "short text", tokens: 3, position: { start: 0, end: 10 } },
    ]);

    const paragraphs = chunk("aaaa aaaa\n\nbbbb bbbb", {
      size: 12,
      overlap: 0,
    });

    expect(paragraphs.map((c) => c.content)).toEqual([
      "aaaa aaaa",
      "bbbb bbbb",
    ]);

    const words = chunk("one two three four five six", {
      size: 10,
      overlap: 4,
    });

    expect(words.map((c) => c.content)).toEqual([
      "one two",
      "two three",
      "four five",
      "six",
    ]);
    expect(
      chunk("abcdefghij", { size: 4, overlap: 0 }).map((c) => c.content),
    ).toEqual(["abcd", "efgh", "ij"]);
    expect(chunk("a\r\nb", { size: 10 }).map((c) => c.content)).toEqual([
      "a\nb",
    ]);
  });

  it("rejects a bad size or overlap", () => {
    expect(() => chunk("x", { size: 0 })).toThrow(/size/);
    expect(() => chunk("x", { size: 4, overlap: 4 })).toThrow(/overlap/);
    expect(() => chunk("x", { overlap: -1 })).toThrow(/overlap/);
  });
});
