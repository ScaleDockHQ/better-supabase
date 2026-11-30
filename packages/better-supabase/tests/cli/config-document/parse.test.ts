import { parseSync } from "oxc-parser";
import { describe, expect, it } from "vitest";

import {
  lineColumn,
  parseSource,
} from "../../../src/cli/config-document/parse.ts";

const sliced = (text: string, offset: number) => {
  const before = text.slice(0, offset);

  return {
    line: before.split("\n").length,
    column: offset - before.lastIndexOf("\n"),
  };
};

describe("lineColumn", () => {
  it("gives the line and column the text before the offset gives", () => {
    const texts = ["", "a", "\n", "ab\ncd\n\nef", "\r\nx\r\n", "\n\nlast"];

    for (const text of texts) {
      for (let offset = 0; offset <= text.length + 2; offset += 1) {
        expect(lineColumn(text, offset)).toEqual(sliced(text, offset));
      }
    }
  });

  it("reads an offset that is not a position the way slice does", () => {
    for (const offset of [-1, -4, 1.5, Number.NaN]) {
      expect(lineColumn("ab\ncd", offset)).toEqual(sliced("ab\ncd", offset));
    }
  });

  it("answers for each of many texts read in turn", () => {
    const texts = Array.from(
      { length: 40 },
      (_, index) => `${"x\n".repeat(index)}end`,
    );

    for (const text of [...texts, ...texts]) {
      expect(lineColumn(text, text.length)).toEqual(sliced(text, text.length));
    }
  });
});

describe("parseSource", () => {
  it("reads the tree, comments and errors the JSON transfer reads", () => {
    const texts = [
      'import { a } from "./a";\n// note\nexport const b = /x+/giu.test(`a`) ? 10n : <T,>(v: T) => v;',
      'const view = <div className={cn("a")}>{items.map((i) => <b key={i} />)}</div>;',
      "const broken = ;",
    ];

    for (const text of texts) {
      const read = parseSource(text);
      const typescript = parseSync("source.ts", text, { sourceType: "module" });

      const json =
        typescript.errors.length > 0
          ? [
              typescript,
              parseSync("source.tsx", text, { sourceType: "module" }),
            ].toSorted((a, b) => a.errors.length - b.errors.length)[0]!
          : typescript;

      expect(read.program).toEqual(json.program);
      expect(read.comments).toEqual(json.comments);
      expect(read.errors).toEqual(json.errors);
    }
  });
});
