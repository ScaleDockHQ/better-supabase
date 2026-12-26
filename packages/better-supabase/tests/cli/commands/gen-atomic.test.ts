import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import {
  chmod,
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, relative, resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { Snapshot } from "../../../src/cli/introspect/types.ts";
import type {
  BetterSupabaseConfig,
  Generator,
} from "../../../src/config/index.ts";

import {
  poll,
  runTasks as runTasksUnchecked,
} from "../../../src/cli/commands/gen-tasks.ts";
import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { GENERATED_HEADER } from "../../../src/cli/gen/emit.ts";
import { getManifest, MANIFEST_FILE } from "../../../src/cli/gen/manifest.ts";
import { plain } from "../../../src/cli/style.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { defineGenerator } from "../../../src/generators/kit.ts";
import { checkingData } from "../data-validator.ts";
import { snapshotFixture } from "../fixtures/library.ts";

const runTasks = checkingData("gen", runTasksUnchecked);

const baseSnapshot = await parseSnapshot(snapshotFixture);

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-gen-atomic-"));
  await mkdir(join(root, "node_modules"), { recursive: true });
  await symlink(
    resolve(import.meta.dirname, "../../.."),
    join(root, "node_modules/better-supabase"),
    "dir",
  );
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

const sha = (text: string): string =>
  createHash("sha256").update(text).digest("hex");

async function treeHashes(dir: string): Promise<Record<string, string>> {
  const out: Record<string, string> = {};

  async function walk(current: string): Promise<void> {
    const entries = await readdir(current, { withFileTypes: true });

    for (const entry of entries) {
      if (entry.name === "node_modules") {
        continue;
      }

      const full = join(current, entry.name);

      if (entry.isDirectory()) {
        await walk(full);
      } else if (entry.isFile()) {
        out[relative(dir, full)] = sha(await readFile(full, "utf-8"));
      }
    }
  }

  await walk(dir);

  return Object.fromEntries(
    Object.entries(out).toSorted(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)),
  );
}

function makeSnapshot(extraColumn?: string): Snapshot {
  if (extraColumn === undefined) {
    return baseSnapshot;
  }

  const cloned = structuredClone(baseSnapshot);

  const customersTable = cloned.generator.tables.find(
    (table) => table.schema === "public" && table.name === "customers",
  );

  if (customersTable !== undefined) {
    const id = customersTable.id;

    const template = cloned.generator.columns.find(
      (column) => column.table_id === id && column.name === "name",
    );

    if (template !== undefined) {
      cloned.generator.columns.push({
        ...template,
        id: `${id}.99`,
        ordinal_position: 99,
        name: extraColumn,
        is_nullable: true,
      });
    }
  }

  return cloned;
}

const seedSrc = resolve(import.meta.dirname, "../../../src/testing/seed.ts");

async function writeSeedEntry(customerName = "Starter"): Promise<void> {
  await mkdir(join(root, "supabase"), { recursive: true });
  await writeFile(
    join(root, "supabase/seed.ts"),
    `import { defineSeed } from ${JSON.stringify(seedSrc)};
import { schema } from "../src/db/generated.ts";

export const seed = defineSeed(schema, {
  customers: {
    starter: {
      id: "00000000-0000-0000-0000-000000000001",
      name: ${JSON.stringify(customerName)},
    },
  },
});
`,
  );
}

const configOf = (overrides: BetterSupabaseConfig = {}) =>
  resolveConfig(
    {
      blocks: ["audit"],
      ...overrides,
      gen: {
        casing: "camel",
        file: "src/db/generated.ts",
        tableModules: false,
        blockModules: false,
        ...overrides.gen,
      },
    },
    root,
  );

describe("atomic multi-task gen publication", () => {
  it("records every selected producer in the manifest and keeps env separate", async () => {
    await writeSeedEntry();

    const bin = join(root, "fake-supabase");
    await writeFile(
      bin,
      `#!/bin/sh\necho '${JSON.stringify({ API_URL: "http://127.0.0.1:54321", PUBLISHABLE_KEY: "sb_publishable_ok" })}'\n`,
    );
    await chmod(bin, 0o755);

    const config = configOf({
      tooling: { env: { file: ".env.local", prefix: "NEXT_PUBLIC_" } },
    });

    const res = await runTasks(["types", "sql", "seed", "env"], {
      config,
      env: { SUPABASE_BIN: bin },
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(res.error).toBeUndefined();
    expect(res.code).toBe(0);
    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(true);
    expect(
      existsSync(join(root, "supabase/seeds/000_better_supabase.sql")),
    ).toBe(true);
    expect(await readFile(join(root, ".env.local"), "utf-8")).toContain(
      "NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_ok",
    );

    const manifest = await getManifest(root);
    const tasks = new Set(manifest.entries.map((entry) => entry.task));

    expect(tasks).toEqual(new Set(["types", "sql", "seed"]));
    expect(manifest.entries.some((entry) => entry.path === ".env.local")).toBe(
      false,
    );

    // Partial run preserves unselected task owners in the manifest.
    await writeSeedEntry("Updated");

    const partial = await runTasks(["seed"], {
      config,
      env: {},
      check: false,
      paint: plain,
    });

    expect(partial.code).toBe(0);

    const afterPartial = await getManifest(root);

    expect(new Set(afterPartial.entries.map((entry) => entry.task))).toEqual(
      new Set(["types", "sql", "seed"]),
    );
    expect(
      await readFile(
        join(root, "supabase/seeds/000_better_supabase.sql"),
        "utf-8",
      ),
    ).toContain("Updated");
  });

  it("preserves all original files and manifest hashes when a late seed task fails", async () => {
    await writeSeedEntry("Before");
    const config = configOf();

    const initial = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(initial.code).toBe(0);

    const beforeHashes = await treeHashes(root);

    // Break the late seed task while also changing the upstream types snapshot.
    await writeFile(
      join(root, "supabase/seed.ts"),
      "export const notASeed = 42;\n",
    );

    const expectedAfterBreak = {
      ...beforeHashes,
      "supabase/seed.ts": sha("export const notASeed = 42;\n"),
    };

    const failed = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot("description"),
      paint: plain,
    });

    expect(failed.code).toBe(1);
    expect(failed.error).toContain("defineSeed");
    expect(await treeHashes(root)).toEqual(expectedAfterBreak);
  });

  it("preserves all original files and manifest hashes when SQL has a hand-edited conflict", async () => {
    await writeSeedEntry("Before");
    const config = configOf();

    const initial = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(initial.code).toBe(0);

    const manifest = await getManifest(root);

    const sqlEntry = manifest.entries.find(
      (entry) => entry.task === "sql" && entry.path.endsWith(".sql"),
    );

    expect(sqlEntry).toBeDefined();

    const sqlPath = join(root, sqlEntry!.path);
    const editedSql = `${await readFile(sqlPath, "utf-8")}\n-- hand edit\n`;
    await writeFile(sqlPath, editedSql);

    const beforeHashes = await treeHashes(root);

    const failed = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot("summary"),
      paint: plain,
    });

    expect(failed.code).toBe(1);
    expect(failed.errorCode).toBe("file_conflict");
    expect(await treeHashes(root)).toEqual(beforeHashes);
  });

  it("rejects cross-task path collisions before writing anything to disk", async () => {
    await writeSeedEntry("Before");
    const config = configOf();

    const initial = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(initial.code).toBe(0);

    const beforeHashes = await treeHashes(root);

    // Same-run collision: seed configured to overwrite types' generated.ts.
    const colliding = configOf({
      database: { seed: { file: "src/db/generated.ts" } },
    });

    const sameRun = await runTasks(["types", "seed"], {
      config: colliding,
      env: {},
      check: false,
      snapshot: makeSnapshot("notes"),
      paint: plain,
    });

    expect(sameRun.code).toBe(1);
    expect(sameRun.errorCode).toBe("file_conflict");
    expect(sameRun.error).toContain("conflicting owners (types and seed)");
    expect(await treeHashes(root)).toEqual(beforeHashes);

    // Partial-run collision: seed alone trying to overwrite a file owned by types.
    const partialRun = await runTasks(["seed"], {
      config: colliding,
      env: {},
      check: false,
      paint: plain,
    });

    expect(partialRun.code).toBe(1);
    expect(partialRun.errorCode).toBe("file_conflict");
    expect(partialRun.error).toContain(
      "owned by types, so seed cannot overwrite it",
    );
    expect(await treeHashes(root)).toEqual(beforeHashes);
  });

  it("rolls back all files when writing the ownership manifest fails", async () => {
    await writeSeedEntry("Before");
    const config = configOf();

    const initial = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(initial.code).toBe(0);

    const beforeHashes = await treeHashes(root);

    const manifestDir = join(root, ".better-supabase");
    await chmod(manifestDir, 0o555);

    try {
      const failed = await runTasks(["types", "sql", "seed"], {
        config,
        env: {},
        check: false,
        snapshot: makeSnapshot("manifest_fail"),
        paint: plain,
      });

      expect(failed.code).toBe(1);
    } finally {
      await chmod(manifestDir, 0o755);
    }

    expect(await treeHashes(root)).toEqual(beforeHashes);
  });

  it("rolls back published writes and manifest when a leftover removal fails", async () => {
    await writeSeedEntry("Before");

    const extra: Generator = defineGenerator({
      name: "extra",
      version: "1.0.0",
      generate: () => [
        {
          path: "src/db/removable/old.ts",
          contents: `${GENERATED_HEADER}\nexport const old = 1;\n`,
        },
      ],
    });

    const initial = await runTasks(["types", "sql", "seed"], {
      config: configOf({ gen: { generators: [extra] } }),
      env: {},
      check: false,
      snapshot: makeSnapshot(),
      paint: plain,
    });

    expect(initial.code).toBe(0);
    expect(existsSync(join(root, "src/db/removable/old.ts"))).toBe(true);

    const beforeHashes = await treeHashes(root);

    // Lock the parent directory so unlinking old.ts fails AFTER new files & manifest were renamed.
    const lockedDir = join(root, "src/db/removable");
    await chmod(lockedDir, 0o555);

    try {
      const failed = await runTasks(["types", "sql", "seed"], {
        config: configOf(),
        env: {},
        check: false,
        snapshot: makeSnapshot("removal_fail"),
        paint: plain,
      });

      expect(failed.code).toBe(1);
    } finally {
      await chmod(lockedDir, 0o755);
    }

    expect(existsSync(join(root, "src/db/removable/old.ts"))).toBe(true);
    expect(await treeHashes(root)).toEqual(beforeHashes);
    expect(
      (await getManifest(root)).entries.map((entry) => entry.path),
    ).toContain("src/db/removable/old.ts");
  });

  it("produces identical results across cold, warm, cache-purged, partial, watch, dry-run and check modes", async () => {
    await writeSeedEntry("Parity");
    const config = configOf();
    const snap = makeSnapshot("parity");

    // 1. Dry-run writes nothing on a clean tree.
    const dry = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      dryRun: true,
      snapshot: snap,
      paint: plain,
    });

    expect(dry.code).toBe(0);
    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(false);
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);

    // 2. Check fails before writing.
    const checkBefore = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: true,
      snapshot: snap,
      paint: plain,
    });

    expect(checkBefore.code).toBe(1);
    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(false);

    // 3. Cold write run.
    const cold = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: snap,
      paint: plain,
    });

    expect(cold.code).toBe(0);

    const coldHashes = await treeHashes(root);

    // 4. Check passes right after cold write.
    const checkAfter = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: true,
      snapshot: snap,
      paint: plain,
    });

    expect(checkAfter.code).toBe(0);

    // 5. Warm run produces byte-identical tree.
    const warm = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: snap,
      paint: plain,
    });

    expect(warm.code).toBe(0);
    expect(await treeHashes(root)).toEqual(coldHashes);

    // 6. Cache-purged run produces byte-identical tree.
    await rm(join(root, "node_modules/.cache"), {
      recursive: true,
      force: true,
    });

    const purged = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      snapshot: snap,
      paint: plain,
    });

    expect(purged.code).toBe(0);
    expect(await treeHashes(root)).toEqual(coldHashes);

    // 7. Partial runs across each task preserve byte-identical tree and manifest.
    for (const task of ["types", "sql", "seed"] as const) {
      const partial = await runTasks([task], {
        config,
        env: {},
        check: false,
        snapshot: snap,
        paint: plain,
      });

      expect(partial.code).toBe(0);
      expect(await treeHashes(root)).toEqual(coldHashes);
    }

    // 8. Watch poll detects a schema change and updates atomically.
    const nextSnap = makeSnapshot("watched");
    const snapFile = join(root, "snapshot.json");
    await writeFile(snapFile, JSON.stringify(nextSnap));

    const watchConfig = configOf({
      database: { source: { snapshot: snapFile } },
    });

    const polled = await poll(
      { config: watchConfig, env: {}, check: false, paint: plain },
      undefined,
      JSON.stringify(snap),
    );

    expect(polled.snapshot).toBeDefined();

    const watched = await runTasks(["types", "sql", "seed"], {
      config,
      env: {},
      check: false,
      ...(polled.snapshot === undefined ? {} : { snapshot: polled.snapshot }),
      paint: plain,
    });

    expect(watched.code).toBe(0);
    expect(
      await readFile(join(root, "src/db/database.types.ts"), "utf-8"),
    ).toContain("watched");
  });
});
