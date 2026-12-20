import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { buildAgentPlan, formatPlan } from "./agent-check.ts";

const ROOT = join(import.meta.dirname, "..");

describe("buildAgentPlan", () => {
  it(
    "identifies workspace, guides, artifacts, checks and prerequisites for a SQL module",
    { timeout: 15_000 },
    () => {
      const plan = buildAgentPlan(
        ["packages/better-supabase/src/sql/modules/tasks.ts"],
        ROOT,
        { distBuilt: false, localEnvExists: false, rgAvailable: true },
      );

      expect(plan.workspaces).toEqual(["packages/better-supabase"]);
      expect(plan.guides).toContain("docs/agents/blocks.md");
      expect(plan.artifacts.map((artifact) => artifact.name)).toContain(
        "golden-sql",
      );
      expect(plan.localChecks.length).toBeGreaterThan(0);

      const stack = plan.prerequisites.find(
        (prereq) => prereq.name === "local Supabase stack",
      );

      expect(stack?.status).toBe("missing");
      expect(stack?.fix).toBe("pnpm supabase:start");
    },
  );

  it("widens selection on unknown paths and never hides missing prerequisites", () => {
    const plan = buildAgentPlan(["unknown-root/mystery.txt"], ROOT, {
      distBuilt: false,
      localEnvExists: false,
      rgAvailable: false,
    });

    expect(plan.widened).toBe(true);
    expect(plan.widenReasons.join("\n")).toContain("unknown-root/mystery.txt");
    expect(
      plan.prerequisites.find((prereq) => prereq.name === "ripgrep (rg)")
        ?.status,
    ).toBe("missing");
  });

  it("formats a readable summary without crashing on empty input", () => {
    const text = formatPlan(
      buildAgentPlan([], ROOT, {
        distBuilt: true,
        localEnvExists: true,
        rgAvailable: true,
      }),
    );

    expect(text).toContain("Files (0):");
    expect(text).toContain("Prerequisites:");
  });
});
