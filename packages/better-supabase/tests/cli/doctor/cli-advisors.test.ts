import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

import type { AdvisorSource, Lint } from "../../../src/cli/doctor/advisors.ts";
import type { ExecResult } from "../../../src/cli/exec.ts";

import {
  cliAdvisors,
  isLoopbackUrl,
  parseIssuesOutput,
  withFallback,
} from "../../../src/cli/doctor/cli-advisors.ts";

const lint = (name: string): Lint => ({
  name,
  title: name,
  level: "WARN",
  facing: "EXTERNAL",
  categories: ["PERFORMANCE"],
  description: "",
  detail: "",
  remediation: "",
  metadata: null,
  cache_key: name,
});

const ok = (stdout: string): ExecResult => ({ code: 0, stdout, stderr: "" });
const LOCAL = "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
const LOCAL_NO_PASSWORD = "postgresql://postgres@127.0.0.1:54322/postgres";

describe("isLoopbackUrl", () => {
  it("only accepts this machine", () => {
    expect(isLoopbackUrl(LOCAL)).toBe(true);
    expect(isLoopbackUrl("postgres://u:p@db.example.com:5432/postgres")).toBe(
      false,
    );
    expect(isLoopbackUrl("not a url")).toBe(false);
  });
});

describe("cliAdvisors", () => {
  it("returns undefined for a remote database or an old CLI", async () => {
    const run = vi.fn(() => Promise.resolve(ok("3.5.0")));

    expect(
      await cliAdvisors({ run, dbUrl: "postgres://h.example.com/db" }),
    ).toBeUndefined();
    expect(run).not.toHaveBeenCalled();
    expect(await cliAdvisors({ run, dbUrl: LOCAL })).toBeUndefined();
  });

  it("runs supabase issues for a category", async () => {
    const saved = readFileSync(
      new URL("fixtures/supabase-issues.json", import.meta.url),
      "utf-8",
    );

    const run = vi.fn((args: readonly string[]) =>
      Promise.resolve(args[0] === "--version" ? ok("3.6.0\n") : ok(saved)),
    );

    const source = await cliAdvisors({ run, dbUrl: LOCAL });
    const lints = await source?.lints("security");

    expect(source?.describe).toBe("database (supabase issues 3.6.0)");
    expect(lints?.map((each) => `${each.level} ${each.cache_key}`)).toEqual([
      "WARN extension_in_public_citext",
      "INFO rls_enabled_no_policy_public_notes",
      "ERROR rls_enabled_no_policy_public_tags",
    ]);
    expect(lints?.[1]).toMatchObject({
      name: "rls_enabled_no_policy",
      categories: ["SECURITY"],
      metadata: { name: "notes", schema: "public" },
    });
    expect(run).toHaveBeenLastCalledWith(
      [
        "issues",
        `--remote=${LOCAL_NO_PASSWORD}`,
        "--type",
        "security",
        "--output-format",
        "json",
      ],
      { env: { PGPASSWORD: "postgres" } },
    );
  });

  it("fails when supabase issues fails, so the caller reads splinter", async () => {
    const source = await cliAdvisors({
      run: (args) =>
        Promise.resolve(
          args[0] === "--version"
            ? ok("3.6.0\n")
            : { code: 1, stdout: "", stderr: "unavailable" },
        ),
      dbUrl: LOCAL,
    });

    await expect(source?.lints("performance")).rejects.toThrow(
      "supabase issues exited with 1: unavailable",
    );
  });

  it("keeps an encoded password off the command line", async () => {
    const run = vi.fn((args: readonly string[]) =>
      Promise.resolve(
        args[0] === "--version" ? ok("3.6.0") : ok('{"issues":[]}'),
      ),
    );

    const source = await cliAdvisors({
      run,
      dbUrl: "postgresql://postgres:p%40ss%3Aword@localhost:54322/postgres",
    });

    await source?.lints("security");

    const [args, options] = run.mock.lastCall as unknown as [
      readonly string[],
      { readonly env?: Record<string, string> },
    ];

    expect(args.join(" ")).not.toContain("p%40ss");
    expect(args).toContain(
      "--remote=postgresql://postgres@localhost:54322/postgres",
    );
    expect(options.env).toEqual({ PGPASSWORD: "p@ss:word" });
  });

  it("sets no PGPASSWORD for a URL without a password", async () => {
    const run = vi.fn((args: readonly string[]) =>
      Promise.resolve(
        args[0] === "--version" ? ok("3.6.0") : ok('{"issues":[]}'),
      ),
    );

    const source = await cliAdvisors({ run, dbUrl: LOCAL_NO_PASSWORD });

    await source?.lints("security");

    expect(run).toHaveBeenLastCalledWith(
      expect.arrayContaining([`--remote=${LOCAL_NO_PASSWORD}`]),
      {},
    );
  });

  it("rejects an issues document of another shape", () => {
    expect(() => parseIssuesOutput("{}")).toThrow("no issues");
    expect(() => parseIssuesOutput('{"issues":[{"title":"x"}]}')).toThrow(
      "unknown issue shape",
    );
    expect(
      parseIssuesOutput(
        '{"issues":[{"id":"x","source":"health","affected":[{}]}]}',
      ),
    ).toEqual([]);
  });
});

describe("withFallback", () => {
  const splinter: AdvisorSource = {
    describe: "database (splinter)",
    lints: () => Promise.resolve([lint("splinter")]),
  };

  it("uses splinter when the CLI is missing", async () => {
    const source = withFallback(() => Promise.resolve(undefined), splinter);

    expect(
      (await source.lints("performance")).map((each) => each.name),
    ).toEqual(["splinter"]);
  });

  it("uses splinter when the CLI fails", async () => {
    const source = withFallback(
      () =>
        Promise.resolve({
          describe: "cli",
          lints: () => Promise.reject(new Error("exit 1")),
        }),
      splinter,
    );

    expect(
      (await source.lints("performance")).map((each) => each.name),
    ).toEqual(["splinter"]);
  });

  it("prefers the CLI when it works", async () => {
    const source = withFallback(
      () =>
        Promise.resolve({
          describe: "cli",
          lints: () => Promise.resolve([lint("cli")]),
        }),
      splinter,
    );

    expect(
      (await source.lints("performance")).map((each) => each.name),
    ).toEqual(["cli"]);
  });
});

describe("parseIssuesOutput edge cases", () => {
  it("skips other sources, fills defaults and rejects unknown shapes", () => {
    const text = JSON.stringify({
      issues: [
        { id: "drift", source: "migrations", affected: [{ id: "x" }] },
        { id: "no_affected", source: "lint" },
        {
          id: "lint_a",
          category: "performance",
          severity: "notice",
          docs_url: "https://example.com/docs",
          affected: [
            "not a record",
            { id: "one", metadata: { schema: "public" } },
            { id: "two", severity: "critical", remediation: "Fix it" },
          ],
        },
      ],
    });

    expect(
      parseIssuesOutput(`Loading...\n${text}`).map((lint) => [
        lint.name,
        lint.level,
        lint.categories,
        lint.remediation,
        lint.metadata,
      ]),
    ).toEqual([
      [
        "lint_a",
        "WARN",
        ["PERFORMANCE"],
        "https://example.com/docs",
        { schema: "public" },
      ],
      ["lint_a", "ERROR", ["PERFORMANCE"], "Fix it", null],
    ]);

    expect(() => parseIssuesOutput("{}")).toThrow("printed no issues");
    expect(() => parseIssuesOutput('{"issues":[{"title":"x"}]}')).toThrow(
      "unknown issue shape",
    );
  });
});
