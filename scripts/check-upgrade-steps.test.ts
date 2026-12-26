import { describe, expect, it } from "vitest";

import type { UpgradeStepFile } from "../packages/better-supabase/src/cli/skills/upgrade-steps.ts";
import type { StepSources } from "./check-upgrade-steps.ts";

import {
  breakingMinors,
  declaresBreaking,
  missingSteps,
  stepProblems,
} from "./check-upgrade-steps.ts";

const step = (
  from: string,
  to: string,
  ids: readonly string[],
  codemods: readonly string[] = [],
): UpgradeStepFile => ({
  from,
  to,
  breaking: Object.fromEntries(ids.map((id) => [id, "Changed."])),
  codemods,
  file: `better-supabase/upgrades/${from}-to-${to}/instructions.md`,
});

const changeset = (id: string, summary: string, type = "minor") => ({
  id,
  summary,
  releases: [{ name: "better-supabase", type }],
});

const problems = (sources: Partial<StepSources>): string[] =>
  missingSteps({
    steps: [],
    changelog: "",
    changesets: [],
    current: "0.126.0",
    next: "0.127.0",
    ...sources,
  });

describe("declaresBreaking", () => {
  it.each([
    "Breaking: `list` is gone.",
    "**Breaking:** `list` is gone.",
    "The header changes. **Breaking.** Check clients.",
    "- Breaking only for a provider that maps keys.",
    "### Breaking changes\n\n1. One.",
    "`list` pages by key. This release is breaking.",
    "Writes are refused.\n\nTo migrate, run `doctor`.",
  ])("finds the marker in %j", (text) => {
    expect(declaresBreaking(text)).toBe(true);
  });

  it.each([
    "Fixes a call that kept breaking on long names.",
    "Adds `list`. Nothing changes for existing code.",
    "This is not a breaking change.",
    "Adds a guide to migrate from another library.",
  ])("finds none in %j", (text) => {
    expect(declaresBreaking(text)).toBe(false);
  });
});

describe("breakingMinors", () => {
  it("lists minors above the upgrade floor, patches included", () => {
    expect(
      breakingMinors(
        [
          "# better-supabase",
          "## 0.126.1\n\n- Breaking: a.",
          "## 0.126.0\n\n- Adds b.",
          "## 0.125.0\n\n- Adds c.",
          "## 0.101.0\n\n- Breaking: d.",
          "## 0.95.0\n\n- Breaking: e.",
          "## 0.9.0\n\n- Breaking: f.",
          "",
        ].join("\n\n"),
      ),
    ).toEqual(["0.126", "0.101"]);
  });
});

describe("missingSteps", () => {
  it("asks for an entry named after each breaking changeset", () => {
    const changesets = [
      changeset("drop-list", "Breaking: `list` is gone."),
      changeset("add-page", "Adds `page`."),
    ];

    const [problem, ...rest] = problems({ changesets });

    expect(rest).toEqual([]);
    expect(problem).toContain(".changeset/drop-list.md");
    expect(problem).toContain("upgrades/0.126-to-0.127/instructions.md");
    expect(problem).toContain('drop-list: "');
    expect(problem).toContain(".agents/rules/maintainer-skills.mdc");

    expect(
      problems({ changesets, steps: [step("0.126", "0.127", ["another"])] }),
    ).toHaveLength(1);
    expect(
      problems({
        changesets,
        steps: [step("0.126", "0.127", ["another", "drop-list"])],
      }),
    ).toEqual([]);
  });

  it("refuses a breaking change that ships as a patch", () => {
    expect(
      problems({
        changesets: [changeset("drop", "Breaking: gone.", "patch")],
        next: "0.126.1",
      }),
    ).toEqual([expect.stringContaining('set "better-supabase": minor')]);
  });

  it("skips a breaking changeset of another package", () => {
    expect(
      problems({
        changesets: [
          {
            id: "other",
            summary: "Breaking: gone.",
            releases: [{ name: "@better-supabase/mollie", type: "minor" }],
          },
        ],
      }),
    ).toEqual([]);
  });

  it("asks for a step for each breaking release", () => {
    const changelog = "## 0.126.0\n\n- Breaking: gone.\n";

    expect(problems({ changelog, next: "0.126.0" })).toEqual([
      expect.stringContaining("a breaking change in 0.126"),
    ]);
    expect(
      problems({
        changelog,
        next: "0.126.0",
        steps: [step("0.125", "0.126", ["gone"])],
      }),
    ).toEqual([]);
  });

  it("reports a step for a release nothing leads to", () => {
    expect(problems({ steps: [step("0.126", "0.128", ["a"])] })).toEqual([
      expect.stringContaining("the next release is 0.127.0"),
    ]);
  });
});

describe("stepProblems", () => {
  const text = "# 0.1 to 0.2\n\n## one\n\n## two\n";

  const row =
    "| [0.1 to 0.2](../upgrades/0.1-to-0.2/instructions.md) | `one`, `two` |";

  it("accepts a step with sections, a real codemod and a row", () => {
    expect(
      stepProblems(
        step(
          "0.1",
          "0.2",
          ["one", "two"],
          ["better-supabase codemod read-many --dry-run"],
        ),
        text,
        row,
      ),
    ).toEqual([]);
  });

  it("reports what is missing", () => {
    const found = stepProblems(
      step(
        "0.3",
        "0.2",
        ["one", "three"],
        ["better-supabase codemod no-such", "rm -rf ."],
      ),
      text,
      "",
    ).join("\n");

    expect(found).toContain("0.3 is not older than 0.2");
    expect(found).toContain('no "## three" section');
    expect(found).toContain('"better-supabase codemod no-such" is not');
    expect(found).toContain('"rm -rf ." is not');
    expect(found).toContain("no row that links");
    expect(
      stepProblems(step("0.1", "0.2", ["one", "three"]), text, row).join("\n"),
    ).toContain("does not name `three`");
  });
});
