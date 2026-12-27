import { describe, expect, it } from "vitest";

import {
  importerCount,
  mirrorTest,
  planSteps,
  RELATED_IMPORTER_CAP,
  setupHelpers,
  workspaceOf,
} from "./check-changed.ts";

describe("workspaceOf", () => {
  it("finds the nearest package", () => {
    expect(workspaceOf("packages/better-supabase/src/cli/diff.ts")).toBe(
      "packages/better-supabase",
    );
  });

  it("returns an empty string for root files", () => {
    expect(workspaceOf("scripts/check-changed.ts")).toBe("");
  });
});

describe("mirrorTest", () => {
  it("maps a source file to its test when the test exists", () => {
    expect(mirrorTest("packages/better-supabase/src/core/result.ts")).toBe(
      "packages/better-supabase/tests/core/result.test.ts",
    );
  });

  it("returns undefined for a file without a mirror", () => {
    expect(mirrorTest("scripts/check-changed.ts")).toBeUndefined();
  });
});

describe("importerCount", () => {
  it("counts importers of importers", () => {
    expect(
      importerCount(
        "packages/better-supabase",
        "packages/better-supabase/src/sql/client-functions.ts",
      ),
    ).toBeGreaterThan(RELATED_IMPORTER_CAP);
  });
});

describe("planSteps", () => {
  it("lints changed migrations with squawk", () => {
    const squawk = planSteps([
      "supabase/migrations/20261215000000_new.sql",
      "supabase/schemas/tags.sql",
    ]).find((step) => step.name.startsWith("squawk"));

    expect(squawk?.name).toBe("squawk 1 migrations");
    expect(squawk?.args).toEqual([
      "supabase/migrations/20261215000000_new.sql",
    ]);
  });

  it("skips generated files and plans lint and typecheck per workspace", () => {
    const names = planSteps([
      "packages/better-supabase/src/cli/diff.ts",
      "packages/better-supabase/src/blocks/hint-codes.generated.ts",
    ]).map((step) => step.name);

    expect(names).toContain("format 1 files");
    expect(names).toContain("lint packages/better-supabase");
    expect(names).toContain("typecheck packages/better-supabase");
  });

  it("runs no related tests for a Vitest config or a file it imports", () => {
    const names = planSteps([
      "packages/better-supabase/vitest.config.ts",
      "packages/better-supabase/tests/unit-shard.ts",
    ]).map((step) => step.name);

    expect(names.some((name) => name.includes("related"))).toBe(false);
  });

  it("leaves the files every test loads through its setup to CI", () => {
    const helper = "packages/better-supabase/tests/cli/data-validator.ts";

    expect(setupHelpers("packages/better-supabase")).toContain(helper);

    const names = planSteps([helper]).map((step) => step.name);

    expect(names.some((name) => name.includes("related"))).toBe(false);
  });

  it("leaves integration test files to the stack", () => {
    const names = planSteps([
      "packages/better-supabase/tests/integration/booking-engagements.integration.test.ts",
    ]).map((step) => step.name);

    expect(names.some((name) => name.startsWith("test "))).toBe(false);
  });

  it("passes lint when every changed file is lint-ignored", () => {
    const lint = planSteps([
      "apps/examples/nextjs/public/sw.js",
      "tests/init-fixture/nextjs/public/sw.js",
    ]).filter((step) => step.name.startsWith("lint"));

    expect(lint.length).toBeGreaterThan(0);

    for (const step of lint) {
      expect(step.args).toContain("--no-error-on-unmatched-pattern");
    }
  });

  it("passes format when every changed file is format-ignored", () => {
    const format = planSteps(["pnpm-lock.yaml"]).find((step) =>
      step.name.startsWith("format"),
    );

    expect(format?.args).toContain("--no-error-on-unmatched-pattern");
  });
});
