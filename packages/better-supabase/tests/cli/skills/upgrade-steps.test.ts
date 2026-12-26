import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import {
  minorOf,
  parseUpgradeStep,
  stepsBetween,
  UPGRADES_DIR,
  upgradeSteps,
} from "../../../src/cli/skills/upgrade-steps.ts";

const text = (fields: string): string => `---\n${fields}\n---\n\n# Step\n`;

const valid =
  'from: "0.1"\nto: "0.2"\nbreaking:\n  a-b: "Says \\"x\\"."\n  c: "C."';

describe("parseUpgradeStep", () => {
  it("reads versions, changes and codemods", () => {
    expect(
      parseUpgradeStep(
        "s.md",
        text(`${valid}\ncodemods:\n  - "better-supabase codemod read-many"`),
      ),
    ).toEqual({
      from: "0.1",
      to: "0.2",
      breaking: { "a-b": 'Says "x".', c: "C." },
      codemods: ["better-supabase codemod read-many"],
    });
    expect(
      parseUpgradeStep(
        "s.md",
        text(`${valid}\ncodemods: []`).replaceAll("\n", "\r\n"),
      ).codemods,
    ).toEqual([]);
  });

  it.each([
    ["# No fields\n", /no frontmatter/],
    [text(valid), /no "codemods" list/],
    [text(`${valid}\ncodemods: []`).replace('"0.1"', "0.1"), /double-quoted/],
    [text('to: "0.2"\nbreaking:\n  a: "A."\ncodemods: []'), /no "from"/],
    [text('from: "0.1"\nbreaking:\n  a: "A."\ncodemods: []'), /no "to"/],
    [text('from: "0.1"\nto: "0.2"\nbreaking:\ncodemods: []'), /no entry under/],
    [text(`${valid}\ncodemods: []\nextra: "x"`), /not a field/],
  ])("refuses a file with another shape (%#)", (contents, problem) => {
    expect(() => parseUpgradeStep("s.md", contents)).toThrow(problem);
    expect(() => parseUpgradeStep("s.md", contents)).toThrow(/^s\.md: /);
  });
});

describe("stepsBetween", () => {
  const steps = ["0.9", "0.10", "0.98", "0.100", "1.0"].map((to) => ({
    from: "0.0",
    to,
    breaking: {},
    codemods: [],
  }));

  const between = (from: string, to: string): string[] =>
    stepsBetween(steps, from, to).map((step) => step.to);

  it("compares minors as numbers and leaves out the starting one", () => {
    expect(between("0.9.3", "0.98.1")).toEqual(["0.10", "0.98"]);
    expect(between("0.98.0", "1.0.0")).toEqual(["0.100", "1.0"]);
    expect(between("0.98.0", "0.99.9")).toEqual([]);
  });

  it("reads a minor off a version", () => {
    expect(minorOf("v0.123.4")).toBe("0.123");
    expect(minorOf("0.95")).toBe("0.95");
  });
});

describe("upgradeSteps", () => {
  let root: string;

  const write = async (folder: string, contents: string): Promise<void> => {
    await mkdir(join(root, UPGRADES_DIR, folder), { recursive: true });
    await writeFile(
      join(root, UPGRADES_DIR, folder, "instructions.md"),
      contents,
    );
  };

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-steps-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it("is empty without an upgrades folder", async () => {
    expect(await upgradeSteps(root)).toEqual([]);
  });

  it("refuses a folder with another name", async () => {
    await write("0.2", text(`${valid}\ncodemods: []`));

    await expect(upgradeSteps(root)).rejects.toThrow(/<from>-to-<to>/);
  });

  it("refuses a folder that disagrees with its file", async () => {
    await write("0.2-to-0.3", text(`${valid}\ncodemods: []`));

    await expect(upgradeSteps(root)).rejects.toThrow(
      /says 0\.1 to 0\.2, the folder 0\.2-to-0\.3/,
    );
  });
});
