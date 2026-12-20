import { describe, expect, it } from "vitest";

import {
  CsvParseError,
  csvHeader,
  csvLines,
  parseCsv,
  toCsv,
} from "../../src/core/csv.ts";

const errorOf = (text: string, strict = true): CsvParseError => {
  try {
    parseCsv(text, { strict });
  } catch (error) {
    if (error instanceof CsvParseError) {
      return error;
    }
  }

  throw new Error("parseCsv did not throw a CsvParseError");
};

describe("parseCsv", () => {
  it("reads the RFC 4180 quoted example", () => {
    expect(parseCsv('"aaa","b""bb","ccc"\r\nzzz,yyy,xxx\r\n')).toEqual([
      ["aaa", 'b"bb', "ccc"],
      ["zzz", "yyy", "xxx"],
    ]);
  });

  it("keeps a comma and a line break inside quotes", () => {
    expect(parseCsv('"a,b","c\r\nd"\r\n')).toEqual([["a,b", "c\r\nd"]]);
  });

  it("round-trips rows that toCsv writes", () => {
    const csv = toCsv([{ name: "Ada", note: 'say "hi"' }]);
    const [header, row] = parseCsv(csv);

    expect(header).toEqual(["name", "note"]);
    expect(row).toEqual(["Ada", 'say "hi"']);
  });

  it("drops a byte order mark and reads another delimiter", () => {
    expect(parseCsv('\uFEFFa;b\r\n1;"2;3"\r\n', { delimiter: ";" })).toEqual([
      ["a", "b"],
      ["1", "2;3"],
    ]);
    expect(parseCsv("a\tb\n", { delimiter: "\t" })).toEqual([["a", "b"]]);
    expect(() => parseCsv("a", { delimiter: '"' })).toThrow(TypeError);
  });

  it("keeps an empty quoted field at the end", () => {
    expect(parseCsv('a,""')).toEqual([["a", ""]]);
  });

  it("reports where a quoted field was left open", () => {
    const error = errorOf('a,b\r\n1,"2\r\n3', false);

    expect(error).toBeInstanceOf(TypeError);
    expect(error).toMatchObject({
      code: "unterminated_quote",
      row: 2,
      column: 2,
    });
    expect(error.message).toBe(
      "CSV row 2, column 2: a quoted field was not closed",
    );
  });

  it("reads stray quotes as text unless strict", () => {
    expect(parseCsv('a,b"c\r\n"d"e,f\r\n')).toEqual([
      ["a", 'b"c'],
      ["de", "f"],
    ]);
    expect(errorOf('a,b"c\r\n')).toMatchObject({
      code: "stray_quote",
      row: 1,
      column: 2,
    });
    expect(errorOf('a,b\r\n"d"e,f\r\n')).toMatchObject({
      code: "stray_quote",
      row: 2,
      column: 1,
    });
  });

  it("refuses ragged rows when strict", () => {
    expect(parseCsv("a,b\r\n1\r\n")).toEqual([["a", "b"], ["1"]]);
    expect(errorOf("a,b\r\n1,2\r\n3\r\n")).toMatchObject({
      code: "ragged_row",
      row: 3,
      column: 2,
    });
    expect(errorOf("a,b\r\n1,2,3\r\n")).toMatchObject({
      code: "ragged_row",
      row: 2,
      column: 3,
    });
  });
});

describe("csvHeader and csvLines", () => {
  it("write the header and the rows apart, escaping formulas by default", () => {
    const rows = [{ a: "=1", b: "x" }];

    expect(csvHeader(["a", "b"])).toBe("a,b\r\n");
    expect(csvLines(rows, ["a", "b"])).toBe("'=1,x\r\n");
    expect(csvLines(rows, ["a", "b"], false)).toBe("=1,x\r\n");
  });
});
