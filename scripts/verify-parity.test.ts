import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const ROOT = join(import.meta.dirname, "..");

function verifyScriptTasks(): string[] {
  // SAFETY: root package.json always has a scripts map.
  const manifest = JSON.parse(
    readFileSync(join(ROOT, "package.json"), "utf-8"),
  ) as { scripts: Record<string, string> };

  const verify = manifest.scripts["verify"] ?? "";
  const firstTurbo = verify.split("&&")[0] ?? "";

  const tokens = firstTurbo
    .replace(/^turbo run\s+/, "")
    .split(/\s+/)
    .filter((token) => token.length > 0 && !token.startsWith("--"));

  return tokens;
}

describe("verify workflow parity", () => {
  it("runs every task from package.json verify inside .github/workflows/verify.yml", () => {
    const workflow = readFileSync(
      join(ROOT, ".github/workflows/verify.yml"),
      "utf-8",
    );

    const tasks = verifyScriptTasks();

    // CI runs `doctor:sarif` instead of plain `doctor` (same inputs, also writes SARIF).
    const ciAlias = { doctor: "doctor:sarif" } as const satisfies Record<
      string,
      string
    >;

    const missing = tasks.filter((task) => {
      // SAFETY: narrowed by `task in ciAlias` before indexing.
      const expected =
        task in ciAlias ? ciAlias[task as keyof typeof ciAlias] : task;

      return !new RegExp(`\\b${expected.replaceAll(":", "\\:")}\\b`).test(
        workflow,
      );
    });

    expect(tasks).toContain("check:example-generated");
    expect(tasks).toContain("suppressions:check");
    expect(missing).toEqual([]);
  });
});
