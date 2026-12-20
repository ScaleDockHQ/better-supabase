import { describe, expect, it } from "vitest";

import {
  checkCorrectionTests,
  filterFixSubjects,
  hasTestOrFixtureChange,
} from "./check-correction-tests.ts";

describe("check-correction-tests", () => {
  it("recognizes fix commits with and without scopes", () => {
    expect(
      filterFixSubjects([
        "feat(sql): add builder",
        "fix: handle empty cursor",
        "fix(doctor): catch return-then-forbidden",
        "docs: update reference",
      ]),
    ).toEqual([
      "fix: handle empty cursor",
      "fix(doctor): catch return-then-forbidden",
    ]);
  });

  it("fails when a fix commit ships without any test or fixture change", () => {
    const result = checkCorrectionTests(
      ["fix(sql): preserve search_path"],
      ["packages/better-supabase/src/sql/builders.ts"],
    );

    expect(result.ok).toBe(false);
    expect(result.fixCommits).toEqual(["fix(sql): preserve search_path"]);
  });

  it("passes when a fix commit ships with a test or doctor fixture", () => {
    expect(
      hasTestOrFixtureChange([
        "packages/better-supabase/tests/cli/doctor/fixtures/regressions/bs125-must-fire.sql",
      ]),
    ).toBe(true);

    const result = checkCorrectionTests(
      ["fix(doctor): handle BS125 regression"],
      [
        "packages/better-supabase/src/cli/doctor/record-leaks.ts",
        "packages/better-supabase/tests/cli/doctor/regression-fixtures.test.ts",
      ],
    );

    expect(result.ok).toBe(true);
  });

  it("passes when no fix commits are present", () => {
    const result = checkCorrectionTests(
      ["docs: trim root AGENTS.md"],
      ["AGENTS.md"],
    );

    expect(result.ok).toBe(true);
  });
});
