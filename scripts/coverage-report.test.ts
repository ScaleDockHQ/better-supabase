import { execFileSync, spawnSync } from "node:child_process";
import {
  existsSync,
  mkdtempSync,
  mkdirSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import type {
  CoverageFinalJson,
  CoverageSummaryJson,
} from "./coverage-report.ts";

import {
  DEFAULT_CLI_THRESHOLDS,
  DEFAULT_GLOBAL_THRESHOLDS,
  analyzeCoverage,
  formatCoverageReport,
} from "./coverage-report.ts";

const ROOT = fileURLToPath(new URL("..", import.meta.url));

const VITEST_BIN = resolve(
  ROOT,
  "packages/better-supabase/node_modules/.bin/vitest",
);

const REPORT_SCRIPT = resolve(ROOT, "scripts/coverage-report.ts");

describe("analyzeCoverage and formatCoverageReport", () => {
  it("reports exact global and CLI deficits and uncovered locations in changed files", () => {
    const summary: CoverageSummaryJson = {
      total: {
        statements: { total: 1000, covered: 965, pct: 96.5 },
        lines: { total: 1000, covered: 970, pct: 97 },
        functions: { total: 200, covered: 194, pct: 97 },
        branches: { total: 500, covered: 450, pct: 90 },
      },
      "/repo/packages/better-supabase/src/cli/example.ts": {
        statements: { total: 100, covered: 95, pct: 95 },
        lines: { total: 100, covered: 96, pct: 96 },
        functions: { total: 50, covered: 48, pct: 96 },
        branches: { total: 100, covered: 89, pct: 89 },
      },
      "/repo/packages/better-supabase/src/core/util.ts": {
        statements: { total: 900, covered: 870, pct: 96.67 },
        lines: { total: 900, covered: 874, pct: 97.11 },
        functions: { total: 150, covered: 146, pct: 97.33 },
        branches: { total: 400, covered: 361, pct: 90.25 },
      },
    };

    const final: CoverageFinalJson = {
      "/repo/packages/better-supabase/src/cli/example.ts": {
        path: "/repo/packages/better-supabase/src/cli/example.ts",
        fnMap: {
          "0": {
            name: "coveredFn",
            decl: {
              start: { line: 3, column: 9 },
              end: { line: 3, column: 18 },
            },
          },
          "1": {
            name: "missedHelper",
            decl: {
              start: { line: 12, column: 9 },
              end: { line: 12, column: 21 },
            },
          },
        },
        f: { "0": 1, "1": 0 },
        branchMap: {
          "0": {
            type: "if",
            locations: [
              { start: { line: 18, column: 2 }, end: { line: 18, column: 20 } },
              { start: { line: 20, column: 9 }, end: { line: 20, column: 25 } },
            ],
          },
        },
        b: { "0": [3, 0] },
      },
      "/repo/packages/better-supabase/src/core/util.ts": {
        path: "/repo/packages/better-supabase/src/core/util.ts",
        fnMap: {
          "0": {
            name: "untouchedOther",
            decl: {
              start: { line: 5, column: 9 },
              end: { line: 5, column: 23 },
            },
          },
        },
        f: { "0": 0 },
        branchMap: {},
        b: {},
      },
    };

    const diagnostics = analyzeCoverage({
      summary,
      final,
      changedFiles: ["packages/better-supabase/src/cli/example.ts"],
      root: "/repo",
    });

    expect(diagnostics.global).toEqual([
      {
        metric: "statements",
        covered: 965,
        total: 1000,
        pct: 96.5,
        threshold: DEFAULT_GLOBAL_THRESHOLDS.statements,
        pctDeficit: 0.5,
        itemsNeeded: 5,
      },
      {
        metric: "lines",
        covered: 970,
        total: 1000,
        pct: 97,
        threshold: DEFAULT_GLOBAL_THRESHOLDS.lines,
        pctDeficit: 0,
        itemsNeeded: 0,
      },
      {
        metric: "functions",
        covered: 194,
        total: 200,
        pct: 97,
        threshold: DEFAULT_GLOBAL_THRESHOLDS.functions,
        pctDeficit: 1,
        itemsNeeded: 2,
      },
      {
        metric: "branches",
        covered: 450,
        total: 500,
        pct: 90,
        threshold: DEFAULT_GLOBAL_THRESHOLDS.branches,
        pctDeficit: 1,
        itemsNeeded: 5,
      },
    ]);

    expect(diagnostics.cli).toEqual([
      {
        metric: "statements",
        covered: 95,
        total: 100,
        pct: 95,
        threshold: DEFAULT_CLI_THRESHOLDS.statements,
        pctDeficit: 2,
        itemsNeeded: 2,
      },
      {
        metric: "lines",
        covered: 96,
        total: 100,
        pct: 96,
        threshold: DEFAULT_CLI_THRESHOLDS.lines,
        pctDeficit: 1,
        itemsNeeded: 1,
      },
      {
        metric: "functions",
        covered: 48,
        total: 50,
        pct: 96,
        threshold: DEFAULT_CLI_THRESHOLDS.functions,
        pctDeficit: 2,
        itemsNeeded: 1,
      },
      {
        metric: "branches",
        covered: 89,
        total: 100,
        pct: 89,
        threshold: DEFAULT_CLI_THRESHOLDS.branches,
        pctDeficit: 2,
        itemsNeeded: 2,
      },
    ]);

    expect(diagnostics.changedFiles).toHaveLength(1);
    expect(diagnostics.changedFiles[0]?.file).toBe(
      "packages/better-supabase/src/cli/example.ts",
    );
    expect(diagnostics.changedFiles[0]?.uncoveredFunctions).toEqual([
      { name: "missedHelper", line: 12, column: 9 },
    ]);
    expect(diagnostics.changedFiles[0]?.uncoveredBranches).toEqual([
      { type: "if", line: 20, column: 9, arm: 1, totalArms: 2 },
    ]);

    const markdown = formatCoverageReport(diagnostics);

    expect(markdown).toContain(
      "Merged coverage diagnostics (threshold failed)",
    );
    expect(markdown).toContain(
      "| statements | 965/1000 | 96.50% | 97% | -0.50% (need +5) |",
    );
    expect(markdown).toContain(
      "| functions | 48/50 | 96.00% | 98% | -2.00% (need +1) |",
    );
    expect(markdown).toContain("`missedHelper` (L12:9)");
    expect(markdown).toContain("if L20:9 [arm 2/2]");
    expect(markdown).not.toContain("untouchedOther");
  });

  it(
    "emits deficits and uncovered locations from a deliberately under-covered merged Vitest fixture even when thresholds fail",
    { timeout: 30_000 },
    () => {
      const dir = mkdtempSync(join(tmpdir(), "bsb-coverage-diag-"));

      try {
        mkdirSync(join(dir, "src/cli"), { recursive: true });
        mkdirSync(join(dir, "tests"), { recursive: true });

        writeFileSync(
          join(dir, "src/cli/sample.ts"),
          [
            "export function classify(value: number): string {",
            "  if (value > 0) {",
            '    return "positive";',
            "  }",
            '  return "non-positive";',
            "}",
            "",
            "export function neverCalled(label: string): string {",
            "  return label.toUpperCase();",
            "}",
            "",
          ].join("\n"),
        );

        writeFileSync(
          join(dir, "tests/sample.test.ts"),
          [
            'import { expect, it } from "vitest";',
            'import { classify } from "../src/cli/sample.ts";',
            "",
            'it("only exercises the positive branch", () => {',
            '  expect(classify(1)).toBe("positive");',
            "});",
            "",
          ].join("\n"),
        );

        writeFileSync(
          join(dir, "vitest.config.ts"),
          [
            'import { argv, env } from "node:process";',
            'import { defineConfig } from "vitest/config";',
            'const mergeReports = argv.some((arg) => arg === "--merge-reports" || arg.startsWith("--merge-reports="));',
            'const isShard = argv.some((arg) => arg.startsWith("--shard"));',
            "const none = { statements: 0, lines: 0, functions: 0, branches: 0 };",
            "export default defineConfig({",
            "  test: {",
            "    coverage: {",
            '      provider: "v8",',
            '      include: ["src/**/*.ts"],',
            "      reporter: env.CI",
            "        ? mergeReports",
            '          ? ["text-summary", "json-summary", "json"]',
            '          : ["text-summary"]',
            '        : ["text-summary"],',
            "      thresholds: isShard",
            '        ? { ...none, "src/cli/**": none, autoUpdate: false }',
            "        : {",
            "            statements: 97,",
            "            lines: 97,",
            "            functions: 98,",
            "            branches: 91,",
            '            "src/cli/**": { statements: 97, lines: 97, functions: 98, branches: 91 },',
            "            autoUpdate: false,",
            "          },",
            "    },",
            "  },",
            "});",
            "",
          ].join("\n"),
        );

        const nodePath = resolve(ROOT, "packages/better-supabase/node_modules");

        // Run a shard in CI mode: individual shards must NOT write json-summary/json.
        const shardRun = spawnSync(
          VITEST_BIN,
          [
            "run",
            "--shard=1/1",
            "--coverage",
            "--reporter=blob",
            "--outputFile=.vitest/blob/blob-1-1.json",
          ],
          {
            cwd: dir,
            env: { ...process.env, CI: "true", NODE_PATH: nodePath },
            encoding: "utf-8",
          },
        );

        expect(shardRun.status).toBe(0);
        expect(existsSync(join(dir, "coverage/coverage-summary.json"))).toBe(
          false,
        );
        expect(existsSync(join(dir, "coverage/coverage-final.json"))).toBe(
          false,
        );

        // Merge reports in CI mode: thresholds MUST fail, yet json reports MUST be written.
        const mergeRun = spawnSync(
          VITEST_BIN,
          ["--merge-reports=.vitest/blob", "--coverage"],
          {
            cwd: dir,
            env: { ...process.env, CI: "true", NODE_PATH: nodePath },
            encoding: "utf-8",
          },
        );

        expect(mergeRun.status).not.toBe(0);
        expect(existsSync(join(dir, "coverage/coverage-summary.json"))).toBe(
          true,
        );
        expect(existsSync(join(dir, "coverage/coverage-final.json"))).toBe(
          true,
        );

        const reportOutput = execFileSync(
          process.execPath,
          [
            REPORT_SCRIPT,
            "--coverage-dir",
            join(dir, "coverage"),
            "--changed",
            join(dir, "src/cli/sample.ts"),
          ],
          { cwd: dir, encoding: "utf-8" },
        );

        expect(reportOutput).toContain(
          "Merged coverage diagnostics (threshold failed)",
        );
        expect(reportOutput).toContain("Global (`src/**/*.ts`)");
        expect(reportOutput).toContain("CLI (`src/cli/**`)");
        expect(reportOutput).toContain("`neverCalled`");
        expect(reportOutput).toContain("Uncovered branches");
        expect(reportOutput).toContain("need +");
      } finally {
        rmSync(dir, { recursive: true, force: true });
      }
    },
  );
});
