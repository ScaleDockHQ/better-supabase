import { describe, expect, it } from "vitest";

import {
  budgetViolations,
  scanText,
  summarizeFindings,
} from "./check-suppression-budget.ts";

describe("scanText", () => {
  it("accepts explained oxlint-disable and flags unexplained ones", () => {
    const text = [
      "// oxlint-disable-next-line no-explicit-any -- external SDK returns unknown payload",
      "const a: any = 1;",
      "// oxlint-disable-next-line no-explicit-any",
      "const b: any = 2;",
    ].join("\n");

    const scan = summarizeFindings(scanText("src/demo.ts", text));

    expect(scan.counts.oxlintDisable).toBe(2);
    expect(scan.counts.unexplainedDisable).toBe(1);
  });

  it("ignores string literals emitted by code generators", () => {
    const text = [
      'const header = "/* oxlint-disable */";',
      'const other = "/* eslint-disable */";',
    ].join("\n");

    const scan = summarizeFindings(scanText("src/cli/gen/emit.ts", text));

    expect(scan.counts.oxlintDisable).toBe(0);
  });

  it("counts @ts-expect-error, @ts-ignore, @ts-nocheck and as unknown as", () => {
    const text = [
      "// @ts-expect-error",
      "// @ts-ignore",
      "// @ts-nocheck",
      "const x = value as unknown as string;",
    ].join("\n");

    const scan = summarizeFindings(scanText("src/bad.ts", text));

    expect(scan.counts).toEqual({
      oxlintDisable: 0,
      unexplainedDisable: 0,
      tsExpectError: 1,
      unexplainedTsExpectError: 1,
      tsIgnore: 1,
      tsNocheck: 1,
      asUnknownAs: 1,
    });
  });
});

describe("budgetViolations", () => {
  it("passes when actual counts are at or below budget and fails on growth", () => {
    const budget = {
      oxlintDisable: 10,
      unexplainedDisable: 0,
      tsExpectError: 1,
      unexplainedTsExpectError: 0,
      tsIgnore: 0,
      tsNocheck: 0,
      asUnknownAs: 5,
    };

    expect(budgetViolations(budget, budget)).toEqual([]);
    expect(
      budgetViolations(
        { ...budget, unexplainedDisable: 1, asUnknownAs: 6 },
        budget,
      ),
    ).toEqual([
      "unexplainedDisable is 1, over budget 0 (+1)",
      "asUnknownAs is 6, over budget 5 (+1)",
    ]);
  });
});
