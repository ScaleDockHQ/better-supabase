import { describe, expect, it } from "vitest";

import {
  AGENTS_BUDGET_BYTES,
  alwaysLoadedSummary,
  authoredAgentsText,
  isAlwaysApplyRule,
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
  it("skips URLs, anchors and fenced code blocks", () => {
    expect(
      localLinks(
        "[a](docs/x.md) [b](https://x.dev) [c](#top) [d](y.md#z)\n```\n[e](nope.md)\n```",
      ),
    ).toEqual(["docs/x.md", "y.md"]);
  });
});

describe("authoredAgentsText", () => {
  it("strips managed blocks before measuring authored text", () => {
    const raw =
      "# Guide\n\nBody.\n\n<!-- BEGIN:turborepo-agent-rules -->\nmanaged\n<!-- END:turborepo-agent-rules -->\n";

    expect(authoredAgentsText(raw)).toBe("# Guide\n\nBody.");
  });
});

describe("isAlwaysApplyRule", () => {
  it("reads alwaysApply from YAML frontmatter", () => {
    expect(
      isAlwaysApplyRule("---\ndescription: x\nalwaysApply: true\n---\nbody"),
    ).toBe(true);
    expect(
      isAlwaysApplyRule("---\ndescription: x\nalwaysApply: false\n---\nbody"),
    ).toBe(false);
  });
});

describe("alwaysLoadedSummary", () => {
  it("counts authored AGENTS.md, alwaysApply rules and nested AGENTS.md files", () => {
    const ruleA = "---\nalwaysApply: true\n---\nhello";

    const summary = alwaysLoadedSummary(
      {
        "AGENTS.md":
          "# Guide\n<!-- BEGIN:reui-agent-rules -->\n1234567890\n<!-- END:reui-agent-rules -->",
        ".agents/rules/a.mdc": ruleA,
        ".agents/rules/b.mdc": "---\nalwaysApply: false\n---\nworld",
      },
      [{ path: ".agents/skills/x/AGENTS.md", bytes: 100 }],
    );

    expect(summary.agentsAuthoredBytes).toBe(Buffer.byteLength("# Guide"));
    expect(summary.alwaysApplyRules).toEqual([
      { path: ".agents/rules/a.mdc", bytes: Buffer.byteLength(ruleA) },
    ]);
    expect(summary.totalAuthoredBytes).toBe(
      Buffer.byteLength("# Guide") + Buffer.byteLength(ruleA) + 100,
    );
  });
});

describe("problemsFor", () => {
  it("passes a small, correct document with large managed blocks", () => {
    const managed = `<!-- BEGIN:turborepo-agent-rules -->\n${"m".repeat(AGENTS_BUDGET_BYTES)}\n<!-- END:turborepo-agent-rules -->`;

    expect(
      problemsFor(
        { "AGENTS.md": `# Guide\n\`pnpm check\` [d](docs/x.md)\n${managed}` },
        new Set(["check"]),
        () => true,
      ),
    ).toEqual([]);
  });

  it("reports authored size, a missing link, a missing script and a nested AGENTS.md", () => {
    const text = `${"x".repeat(AGENTS_BUDGET_BYTES)} \`pnpm gone\` [d](nope.md)`;

    expect(
      problemsFor(
        { "AGENTS.md": text },
        new Set(),
        () => false,
        new Set(),
        new Set(),
        [{ path: ".agents/skills/foo/AGENTS.md", bytes: 500 }],
      ),
    ).toHaveLength(4);
  });

  it("checks links in rules, docs/agents and agent-tasks", () => {
    const issues = problemsFor(
      {
        ".agents/rules/r.mdc": "[missing](nope.md)",
        "docs/agents/a.md": "[missing](nope.md)",
        "scripts/agent-tasks/t.md": "[missing](nope.md)",
      },
      new Set(),
      () => false,
    );

    expect(issues).toHaveLength(3);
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
