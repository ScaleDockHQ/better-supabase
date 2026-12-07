import { describe, expect, it } from "vitest";

import { scanSql } from "../../../src/cli/schema-reader/index.ts";
import { Source } from "../../../src/cli/schema-reader/source.ts";
import {
  partsFrom,
  statementSpansFrom,
  statementsFromSpans,
} from "../../../src/cli/schema-reader/statements.ts";

const TEXT =
  "-- naïve 🙂 note\ncreate table café (x text default 'ü;');\n/* ✓ */ select 'é' /* end */;\n";

const sourceOf = async (text: string): Promise<Source> =>
  new Source(text, await scanSql(text));

describe("Source.charOffset", () => {
  it("turns byte offsets into string offsets, in order and out of order", async () => {
    const source = await sourceOf(TEXT);
    const offsets = source.tokens.map((token) => token.start);

    const expected = offsets.map(
      (offset) => source.bytes.subarray(0, offset).toString("utf-8").length,
    );

    expect(offsets.map((offset) => source.charOffset(offset))).toEqual(
      expected,
    );
    expect(
      offsets.toReversed().map((offset) => source.charOffset(offset)),
    ).toEqual(expected.toReversed());
  });
});

describe("statement spans", () => {
  it("rebuild the statements from the parts with multibyte text", async () => {
    const source = await sourceOf(TEXT);
    const spans = statementSpansFrom(source);

    expect(spans.map((span) => TEXT.slice(span.start, span.end))).toEqual([
      "create table café (x text default 'ü;')",
      "select 'é'",
    ]);
    expect(statementsFromSpans(partsFrom(source), spans)).toEqual([
      { text: "create table café (x text default 'ü;')", line: 2 },
      { text: "select 'é'", line: 3 },
    ]);
  });
});
