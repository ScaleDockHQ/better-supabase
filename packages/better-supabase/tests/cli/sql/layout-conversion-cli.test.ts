import { createHash } from "node:crypto";
import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { runDbQuery } from "../../../src/cli/commands/db.ts";
import { runStagedPipeline } from "../../../src/cli/commands/gen-pipeline.ts";
import { runTasks } from "../../../src/cli/commands/gen-tasks.ts";
import { stagePowerSync } from "../../../src/cli/commands/powersync.ts";
import { stageSeed } from "../../../src/cli/commands/seed.ts";
import { runUpgrade } from "../../../src/cli/commands/upgrade.ts";
import { getManifest, writeManifest } from "../../../src/cli/gen/manifest.ts";
import { getSchemaFactsLeniently } from "../../../src/cli/schema-reader/index.ts";
import { formatRenderedSqlFile } from "../../../src/cli/sql/format.ts";
import { clearRenderMemory } from "../../../src/cli/sql/render-cache.ts";
import { plain } from "../../../src/cli/style.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import {
  blockFileState,
  extractSqlObjects,
  moduleLayout,
  renderBlocks,
} from "../../../src/sql/index.ts";

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-layout-cli-"));
  clearRenderMemory();
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

async function treeHashes(dir: string): Promise<Record<string, string>> {
  const out: Record<string, string> = {};

  async function walk(current: string, prefix: string): Promise<void> {
    const entries = await readdir(current, { withFileTypes: true }).catch(
      () => [],
    );

    for (const entry of entries.toSorted((a, b) =>
      a.name.localeCompare(b.name),
    )) {
      if (entry.name === "node_modules") {
        continue;
      }

      const full = join(current, entry.name);
      const rel = prefix === "" ? entry.name : `${prefix}/${entry.name}`;

      if (entry.isDirectory()) {
        await walk(full, rel);
      } else if (entry.isFile()) {
        const bytes = await readFile(full);
        out[rel] = createHash("sha256").update(bytes).digest("hex");
      }
    }
  }

  await walk(dir, "");

  return out;
}

describe("SQL formatting and checked layout conversion CLI", () => {
  it("generates formatted flat and structured layouts offline with byte-stable second runs", async () => {
    const flatConfig = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "flat" } },
      },
      root,
    );

    const firstFlat = await runTasks(["sql"], {
      config: flatConfig,
      env: {},
      check: false,
      paint: plain,
    });

    expect(firstFlat.code).toBe(0);

    const flatHashes = await treeHashes(root);

    const secondFlat = await runTasks(["sql"], {
      config: flatConfig,
      env: {},
      check: false,
      paint: plain,
    });

    expect(secondFlat.code).toBe(0);
    expect(await treeHashes(root)).toEqual(flatHashes);

    const flatCheck = await runTasks(["sql"], {
      config: flatConfig,
      env: {},
      check: true,
      paint: plain,
    });

    expect(flatCheck.code).toBe(0);

    const structuredRoot = await mkdtemp(join(tmpdir(), "bsb-layout-struct-"));

    try {
      const structuredConfig = resolveConfig(
        {
          blocks: ["organizations", "profiles"],
          database: { sql: { layout: "structured" } },
        },
        structuredRoot,
      );

      const firstStruct = await runTasks(["sql"], {
        config: structuredConfig,
        env: {},
        check: false,
        paint: plain,
      });

      expect(firstStruct.code).toBe(0);

      const structHashes = await treeHashes(structuredRoot);

      expect(
        Object.keys(structHashes).some((path) =>
          path.endsWith("/profiles/better_supabase/tables/profiles.sql"),
        ),
      ).toBe(true);

      const secondStruct = await runTasks(["sql"], {
        config: structuredConfig,
        env: {},
        check: false,
        paint: plain,
      });

      expect(secondStruct.code).toBe(0);
      expect(await treeHashes(structuredRoot)).toEqual(structHashes);

      const structCheck = await runTasks(["sql"], {
        config: structuredConfig,
        env: {},
        check: true,
        paint: plain,
      });

      expect(structCheck.code).toBe(0);
    } finally {
      await rm(structuredRoot, { recursive: true, force: true });
    }
  });

  it("previews owners, renamed paths, grants, indexes and dependencies without writing on --dry-run / --plan", async () => {
    const config = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "flat" } },
      },
      root,
    );

    expect(
      (await runTasks(["sql"], { config, env: {}, check: false, paint: plain }))
        .code,
    ).toBe(0);

    const appFile = "supabase/schemas/010_app_notes.sql";
    await writeFile(
      join(root, appFile),
      "create table public.app_notes (id uuid primary key);\n",
    );

    const beforeHashes = await treeHashes(root);

    const dryRun = await runUpgrade(
      config,
      { layout: "structured", "dry-run": true },
      plain,
    );

    expect(dryRun.code).toBe(0);
    expect(dryRun.output).toContain("SQL layout conversion to structured");
    expect(dryRun.output).toContain("owners:");
    expect(dryRun.output).toContain("renamed paths");
    expect(dryRun.output).toContain("grants:");
    expect(dryRun.output).toContain("indexes:");
    expect(dryRun.output).toContain("dependencies:");
    expect(dryRun.output).toContain("ready to convert");
    expect(await treeHashes(root)).toEqual(beforeHashes);

    const planned = await runUpgrade(
      config,
      { layout: "structured", plan: true },
      plain,
    );

    expect(planned.code).toBe(0);
    expect(planned.output).toBe(dryRun.output);
    expect(await treeHashes(root)).toEqual(beforeHashes);
  });

  it("refuses unmanaged path collisions and hand-edited owned files without modifying disk", async () => {
    const config = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "flat" } },
      },
      root,
    );

    expect(
      (await runTasks(["sql"], { config, env: {}, check: false, paint: plain }))
        .code,
    ).toBe(0);

    // 1. Collision with an unmanaged file at a target structured path.
    const collisionPath =
      "supabase/schemas/profiles/better_supabase/tables/profiles.sql";

    await mkdir(
      join(root, "supabase/schemas/profiles/better_supabase/tables"),
      { recursive: true },
    );

    await writeFile(
      join(root, collisionPath),
      "-- hand-authored unmanaged SQL\nselect 1;\n",
    );

    const beforeCollision = await treeHashes(root);

    const blockedCollision = await runUpgrade(
      config,
      { layout: "structured" },
      plain,
    );

    expect(blockedCollision.code).toBe(1);
    expect(blockedCollision.errorCode).toBe("file_conflict");
    expect(blockedCollision.error).toContain("collision");
    expect(blockedCollision.output).toContain(collisionPath);
    expect(await treeHashes(root)).toEqual(beforeCollision);

    await rm(join(root, "supabase/schemas/profiles"), {
      recursive: true,
      force: true,
    });

    // 2. Hand-edited owned flat file.
    const flatProfiles = join(
      root,
      "supabase/schemas/900_better_supabase_022_profiles.sql",
    );

    const original = await readFile(flatProfiles, "utf-8");
    await writeFile(flatProfiles, `${original}\n-- custom hand edit\n`);

    const beforeEdit = await treeHashes(root);

    const blockedEdit = await runUpgrade(
      config,
      { layout: "structured" },
      plain,
    );

    expect(blockedEdit.code).toBe(1);
    expect(blockedEdit.errorCode).toBe("file_conflict");
    expect(blockedEdit.error).toContain("hand-edited");
    expect(blockedEdit.output).toContain(
      "900_better_supabase_022_profiles.sql",
    );
    expect(await treeHashes(root)).toEqual(beforeEdit);
  });

  it("replaces only confirmed owned paths in one commit, keeps grants and policies with their objects, and preserves unselected manifest owners", async () => {
    const config = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "flat" } },
      },
      root,
    );

    expect(
      (await runTasks(["sql"], { config, env: {}, check: false, paint: plain }))
        .code,
    ).toBe(0);

    // Record an unrelated task's entry in the manifest so we verify preservation.
    await mkdir(join(root, "src/db"), { recursive: true });
    await writeFile(
      join(root, "src/db/database.types.ts"),
      "export type Database = {};\n",
    );
    const manifestBefore = await getManifest(root);
    await writeManifest(root, [
      ...Object.values(manifestBefore.entries),
      {
        path: "src/db/database.types.ts",
        hash: "sha256:0000000000000000000000000000000000000000000000000000000000000000",
        task: "types",
      },
    ]);

    const appFile = "supabase/schemas/010_app_notes.sql";
    const appSql = "create table public.app_notes (id uuid primary key);\n";
    await writeFile(join(root, appFile), appSql);

    const converted = await runUpgrade(config, { layout: "structured" }, plain);

    expect(converted.code).toBe(0);

    // Unmanaged app file survived untouched.
    expect(await readFile(join(root, appFile), "utf-8")).toBe(appSql);

    // Old owned flat files were removed.
    const afterHashes = await treeHashes(root);

    expect(
      Object.keys(afterHashes).some((path) =>
        path.includes("900_better_supabase_022_profiles.sql"),
      ),
    ).toBe(false);

    // New structured files exist and keep grants/policies co-located with their owning tables.
    const profilesTablePath =
      "supabase/schemas/profiles/better_supabase/tables/profiles.sql";

    const profilesTableSql = await readFile(
      join(root, profilesTablePath),
      "utf-8",
    );

    expect(blockFileState(profilesTableSql)).toBe("clean");

    const profileObjects = extractSqlObjects(profilesTableSql);

    expect(profileObjects.some((obj) => obj.kind === "table")).toBe(true);
    expect(profileObjects.some((obj) => obj.kind === "policy")).toBe(true);
    expect(
      profileObjects.some(
        (obj) => obj.kind === "grant" || obj.kind === "revoke",
      ),
    ).toBe(true);

    // No table/routine grant or policy leaked into a standalone schema.sql file.
    const schemaOnlyFiles = Object.keys(afterHashes).filter((rel) =>
      rel.endsWith("/schema.sql"),
    );

    for (const rel of schemaOnlyFiles) {
      const text = await readFile(join(root, rel), "utf-8");
      const objs = extractSqlObjects(text);

      expect(
        objs.filter(
          (obj) =>
            (obj.kind === "policy" ||
              obj.kind === "grant" ||
              obj.kind === "revoke") &&
            obj.owner !== undefined &&
            !obj.owner.startsWith("schema:"),
        ),
      ).toEqual([]);
    }

    // Manifest was updated for sql and preserved the unselected types owner.
    const manifestAfter = await getManifest(root);

    expect(
      manifestAfter.entries.find(
        (entry) => entry.path === "src/db/database.types.ts",
      )?.task,
    ).toBe("types");
    expect(
      manifestAfter.entries.find((entry) => entry.path === profilesTablePath)
        ?.task,
    ).toBe("sql");

    // --check succeeds against the converted layout.
    const structuredConfig = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "structured" } },
      },
      root,
    );

    const checkStructured = await runUpgrade(
      structuredConfig,
      { layout: "structured", check: true },
      plain,
    );

    expect(checkStructured.code).toBe(0);

    // Converting back to flat also succeeds cleanly.
    const backToFlat = await runUpgrade(
      structuredConfig,
      { layout: "flat" },
      plain,
    );

    expect(backToFlat.code).toBe(0);
    expect(
      await readFile(
        join(root, "supabase/schemas/900_better_supabase_022_profiles.sql"),
        "utf-8",
      ),
    ).toContain("create table");
  });

  it("refuses layout conversion under the migrations workflow", async () => {
    const config = resolveConfig(
      { blocks: ["profiles"], database: { sql: { workflow: "migrations" } } },
      root,
    );

    const refused = await runUpgrade(config, { layout: "structured" }, plain);

    expect(refused.code).toBe(1);
    expect(refused.errorCode).toBe("config_invalid");
  });

  it("keeps formatted inventory and tasks DDL lines outside routine bodies under 400 characters", async () => {
    for (const block of ["inventory", "tasks"] as const) {
      const files = renderBlocks([block], {}).filter(
        (file) => file.module === block && file.kind === "schema",
      );

      expect(files.length).toBeGreaterThan(0);

      for (const file of files) {
        const formatted = await formatRenderedSqlFile(file);

        // Routine bodies inside $$...$$ stay verbatim (preserveRoutineBodies: true)
        // so pg_proc.prosrc does not drift from existing migrations.
        const ddlOnly = formatted.contents.replaceAll(
          /\$\$[\s\S]*?\$\$/g,
          "$$$$",
        );

        const longLines = ddlOnly
          .split("\n")
          .filter((line) => line.length >= 400);

        expect(longLines).toEqual([]);
        expect(blockFileState(formatted.contents)).toBe("clean");
      }
    }
  });

  it("leaves unrelated structured files byte-identical when one block routine changes", async () => {
    const baseConfig = resolveConfig(
      {
        blocks: ["organizations", "profiles", "tasks"],
        database: { sql: { layout: "structured" } },
      },
      root,
    );

    const baseFiles = await Promise.all(
      renderBlocks(baseConfig.blockNames, moduleLayout(baseConfig))
        .filter((file) => file.kind === "schema")
        .map((file) => formatRenderedSqlFile(file)),
    );

    const baseMap = new Map(
      baseFiles.map((file) => [file.path, file.contents]),
    );

    // Toggle a single routine-affecting option (e.g. profiles display name or tasks extra column / config).
    const changedConfig = resolveConfig(
      {
        blocks: {
          organizations: {},
          profiles: {},
          tasks: { options: { maxAssignees: 25 } },
        },
        database: { sql: { layout: "structured" } },
      },
      root,
    );

    const changedFiles = await Promise.all(
      renderBlocks(changedConfig.blockNames, moduleLayout(changedConfig))
        .filter((file) => file.kind === "schema")
        .map((file) => formatRenderedSqlFile(file)),
    );

    const unrelatedChanged = changedFiles.filter(
      (file) =>
        !file.path.includes("/tasks/") &&
        baseMap.get(file.path) !== file.contents,
    );

    expect(unrelatedChanged).toEqual([]);
    expect(changedFiles.length).toBeGreaterThan(10);
  });

  it("applies default arguments on upgrade, db query, powersync and seed staging", async () => {
    const config = resolveConfig(
      { blocks: ["profiles"], database: { sql: { workflow: "migrations" } } },
      root,
    );

    const refused = await runUpgrade(config, { layout: "structured" });

    expect(refused.code).toBe(1);

    await expect(runDbQuery(config, { _: [] }, {})).rejects.toThrow(
      "Pass at least one SQL file.",
    );

    const ps = await stagePowerSync(config, {});

    expect(ps.kind).toBe("done");

    await expect(stageSeed(config, {}, {})).rejects.toThrow(/seed/i);
  });

  it("covers lenient schema reads, layout --check, default upgrade clock, and staged pipeline steps", async () => {
    const failures = await getSchemaFactsLeniently([
      {
        path: "ok.sql",
        text: "create table public.items (id uuid primary key);",
      },
      { path: "bad.sql", text: "create table (;;;" },
    ]);

    expect(failures).toHaveLength(1);

    const declConfig = resolveConfig(
      {
        blocks: ["organizations", "profiles"],
        database: { sql: { layout: "structured" } },
      },
      root,
    );

    // Missing schema directory triggers walk catch + check failure (needsWork=true).
    const missingCheck = await runUpgrade(
      declConfig,
      { layout: "structured", check: true },
      plain,
    );

    expect(missingCheck.code).toBe(1);
    expect(missingCheck.errorCode).toBe("check_failed");

    // Apply layout, then verify --check passes cleanly (evaluates removed.some).
    expect(
      (await runUpgrade(declConfig, { layout: "structured" }, plain)).code,
    ).toBe(0);
    expect(
      (
        await runUpgrade(
          declConfig,
          { layout: "structured", check: true },
          plain,
        )
      ).code,
    ).toBe(0);

    // Narrowing blocks triggers removed.some((path) => previouslyOwned.has(path)).
    const narrowed = resolveConfig(
      { blocks: ["profiles"], database: { sql: { layout: "structured" } } },
      root,
    );

    expect(
      (await runUpgrade(narrowed, { layout: "structured", check: true }, plain))
        .code,
    ).toBe(1);

    // Default `now` on runUpgrade runs through dataMigration on organizations block.
    const checked = await runUpgrade(declConfig, { check: true });

    expect(checked.code).toBe(1);

    // Staged pipeline powersync step + previous failure abort branch.
    const psResults = await runStagedPipeline(["powersync"], {
      config: declConfig,
      env: {},
      check: false,
      dryRun: true,
      force: false,
      paint: plain,
    });

    expect(psResults).toHaveLength(1);

    const aborted = await runStagedPipeline(
      ["sql"],
      {
        config: declConfig,
        env: {},
        check: false,
        dryRun: true,
        force: false,
        paint: plain,
      },
      undefined,
      [{ task: "env", result: { code: 1, error: "env failed" } }],
    );

    expect(aborted[0]?.result.code).toBe(1);
  });
});
