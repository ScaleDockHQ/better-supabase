import { describe, expect, it } from "vitest";

import {
  AGENTS_BUDGET_BYTES,
  localLinks,
  pnpmCommands,
  pnpmScripts,
  problemsFor,
  regenNames,
} from "./check-agent-docs.ts";

describe("pnpmScripts", () => {
  it("names scripts and skips built-in commands", () => {
    expect(
      pnpmScripts("Run `pnpm check`, `pnpm install` and `pnpm db:gen`."),
    ).toEqual(["check", "db:gen"]);
  });
});

describe("localLinks", () => {
  it("skips URLs and anchors", () => {
    expect(
      localLinks("[a](docs/x.md) [b](https://x.dev) [c](#top) [d](y.md#z)"),
    ).toEqual(["docs/x.md", "y.md"]);
  });
});

describe("problemsFor", () => {
  it("passes a small, correct document", () => {
    expect(
      problemsFor(
        { "AGENTS.md": "`pnpm check` [d](docs/x.md)" },
        new Set(["check"]),
        () => true,
      ),
    ).toEqual([]);
  });

  it("reports size, a missing link and a missing script", () => {
    const text = `${"x".repeat(AGENTS_BUDGET_BYTES)} \`pnpm gone\` [d](nope.md)`;

    expect(
      problemsFor({ "AGENTS.md": text }, new Set(), () => false),
    ).toHaveLength(3);
  });

  it("reports a regen entry the registry lacks", () => {
    expect(
      problemsFor(
        { ".agents/rules/x.mdc": "`pnpm regen catalog gone`" },
        new Set(["regen"]),
        () => true,
        new Set(["catalog"]),
      ),
    ).toEqual([
      ".agents/rules/x.mdc names `pnpm regen gone`, which `pnpm regen --list` lacks",
    ]);
  });
});

describe("regenNames", () => {
  it("reads every name and skips flags and placeholders", () => {
    expect(
      regenNames(
        "`pnpm regen exports bundle`, `pnpm regen --all`, `pnpm regen <name>`",
      ),
    ).toEqual(["exports", "bundle"]);
  });
});

describe("pnpmCommands", () => {
  it("reads the commands section and keeps those that run a script", () => {
    expect(
      pnpmCommands(
        "Usage: pnpm\n\nCommands:\n  catalog   Manage catalogs\n  test      Runs the test script\n  doctor    Diagnose\n\nOptions:\n  -C, --dir  Dir\n",
      ),
    ).toEqual(new Set(["catalog", "doctor"]));
  });

  it("reports a script that a pnpm command shadows", () => {
    expect(
      problemsFor(
        { "AGENTS.md": "`pnpm catalog`" },
        new Set(["catalog"]),
        () => true,
        new Set(),
        new Set(["catalog"]),
      ),
    ).toEqual([
      "AGENTS.md names `pnpm catalog`, which runs pnpm's own command; write `pnpm run catalog` or `pnpm regen`",
    ]);
  });
});
