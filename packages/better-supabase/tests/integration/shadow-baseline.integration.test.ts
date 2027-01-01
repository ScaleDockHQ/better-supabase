import { cp, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { InStackDiffResult } from "../../src/cli/in-stack-diff.ts";

import { createPlanStore } from "../../src/cli/cache/plan-store.ts";
import { inStackDiff } from "../../src/cli/in-stack-diff.ts";
import { schemaPaths } from "../../src/cli/supabase-config.ts";
import { dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const REPO = join(import.meta.dirname, "../../../..");

/**
 * Whether pg-delta's co-located shadow starts from the Supabase platform
 * baseline (ADR 1325). Today it does not, so a clean stack plans default
 * privilege changes, grants in `public` and extension drops, and `db diff`
 * refuses them. When the shadow gains the baseline, this test fails on the
 * first assertion: set this to `true`, and the clean stack must plan nothing.
 */
const SHADOW_HAS_BASELINE = false;

const PROBE = "alter table public.notes add column bsb_probe text;\n";

/** The plan's statements that are not ones the shadow invents. */
const own = (result: InStackDiffResult): string[] => {
  const invented = new Set(result.platform.map((statement) => statement.sql));

  return result.sql
    .split("\n\n")
    .map((statement) => statement.trim())
    .filter((statement) => statement !== "" && !invented.has(statement));
};

// The repo's own schema files against the stack its migrations built: the
// clean case `db diff` meets on every Supabase stack, and one added column.
// Suites that ran earlier on the same stack can leave objects behind, so data
// loss and coverage gaps are let through, and the added column is checked as
// the difference between the two plans rather than as the whole plan.
describe.skipIf(!live)("db diff against the Supabase platform baseline", () => {
  let root = "";
  let files: readonly string[] = [];
  /** What the clean plan holds besides the statements the shadow invents. */
  let residue: string[] = [];

  const run = (
    at: string,
    options: { cached?: boolean; allow?: boolean; extra?: string[] } = {},
  ): Promise<InStackDiffResult> =>
    inStackDiff({
      url: dbUrl,
      root: at,
      env: {},
      files: [...files, ...(options.extra ?? [])],
      schemasDir: "supabase/schemas",
      migrations: [],
      allowDataLoss: true,
      allowAccessWidening: true,
      strictCoverage: false,
      allowPlatformStatements: options.allow === true,
      ...(options.cached === true
        ? {
            planCache: {
              store: createPlanStore(join(root, "cache"), "test"),
              tools: "pg-delta@test:pg-topo@test",
            },
          }
        : {}),
    });

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-shadow-baseline-"));
    await cp(join(REPO, "supabase/schemas"), join(root, "supabase/schemas"), {
      recursive: true,
    });
    await writeFile(join(root, "supabase/schemas/zz_probe.sql"), PROBE);
    files = (await schemaPaths(REPO, undefined, "pg-delta")).files.filter(
      (file) => file !== "supabase/schemas/zz_probe.sql",
    );
  });

  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  // Each plan of the repo's files takes about a minute on a CI runner, so the
  // suite makes three: the refused clean plan, the allowed clean plan (then
  // served from the cache), and the one-change plan without the cache.
  it("refuses a clean stack's plan and keeps nothing in the cache", async () => {
    const refused = await run(REPO, { cached: true });

    expect(refused.cache).toBe("miss");
    expect(refused.platform.length > 0).toBe(!SHADOW_HAS_BASELINE);
    expect(refused.platformBlocked).toBe(!SHADOW_HAS_BASELINE);
    expect(refused.sql === "").toBe(!SHADOW_HAS_BASELINE);
  }, 300_000);

  it("plans only the statements the shadow invents when they are allowed, with and without the cache", async () => {
    const stored = await run(REPO, { cached: true, allow: true });
    const served = await run(REPO, { cached: true, allow: true });

    // The refused run before kept no plan, so this one plans afresh.
    expect(stored.cache === "miss").toBe(!SHADOW_HAS_BASELINE);
    expect(served.cache).toBe("hit");
    expect(served.sql).toBe(stored.sql);

    residue = own(stored);

    const kinds = new Set(stored.platform.map((statement) => statement.kind));

    expect(kinds.has("default privileges")).toBe(!SHADOW_HAS_BASELINE);
    expect(kinds.has("extension")).toBe(!SHADOW_HAS_BASELINE);
  }, 300_000);

  it("plans one added column as that column next to what the shadow invents", async () => {
    const fresh = await run(root, {
      allow: true,
      extra: ["supabase/schemas/zz_probe.sql"],
    });

    expect(
      own(fresh).filter((statement) => !residue.includes(statement)),
    ).toEqual(['ALTER TABLE "public"."notes" ADD COLUMN "bsb_probe" text;']);
  }, 300_000);
});
