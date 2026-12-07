import { describe, expect, it } from "vitest";

import { parseTap, tapProblem } from "../../../src/cli/pgtap/tap.ts";

describe("parseTap", () => {
  it("counts passes, failures and TODO lines", () => {
    const summary = parseTap(
      [
        "1..4",
        "ok 1 - first",
        "not ok 2 - second",
        "# Failed test 2",
        "not ok 3 - later # TODO not built",
        "ok 4",
      ].join("\n"),
    );

    expect(summary).toEqual({
      planned: 4,
      skipped: false,
      passed: 2,
      failed: ["not ok 2 - second"],
      todo: 1,
    });
    expect(tapProblem(summary)).toBe("1 test(s) failed: not ok 2 - second");
  });

  it("passes a skipped file and a complete plan", () => {
    expect(
      tapProblem(parseTap("1..0 # SKIP no stripe schema")),
    ).toBeUndefined();
    expect(tapProblem(parseTap("1..2\nok 1\nok 2"))).toBeUndefined();
  });

  it("fails a short run, a missing plan and an empty file", () => {
    expect(tapProblem(parseTap("1..3\nok 1\nok 2"))).toBe(
      "planned 3 test(s) and ran 2",
    );
    expect(tapProblem(parseTap("ok 1"))).toBe("printed no plan");
    expect(tapProblem(parseTap(""))).toBe("printed no tests");
  });
});
