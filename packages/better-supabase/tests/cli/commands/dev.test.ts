import { existsSync } from "node:fs";
import {
  mkdir,
  mkdtemp,
  readFile,
  rm,
  utimes,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import {
  createSelfWriteGuard,
  missingOutputs,
  resolveWatchPlan,
} from "../../../src/cli/commands/dev.ts";
import { MANIFEST_FILE, writeManifest } from "../../../src/cli/gen/manifest.ts";
import { run } from "../../../src/cli/index.ts";
import { fileWaker, sleep, watchLoop } from "../../../src/cli/watch.ts";
import { resolveConfig } from "../../../src/config/index.ts";

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-dev-"));
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("dev watch plan", () => {
  it("watches imported config files, resolved schema paths, task dependencies and missing outputs", async () => {
    await mkdir(join(root, "config"), { recursive: true });
    await mkdir(join(root, "db/custom-schemas"), { recursive: true });
    await mkdir(join(root, "supabase"), { recursive: true });
    await mkdir(join(root, "src/lib"), { recursive: true });

    const helper = join(root, "config/shared.ts");
    const configFile = join(root, "better-supabase.config.ts");
    await writeFile(helper, "export const schemaDir = 'db/custom-schemas';\n");
    await writeFile(
      configFile,
      "import { schemaDir } from './config/shared.ts';\nexport default { schemaDir };\n",
    );
    await writeFile(
      join(root, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = ["../db/custom-schemas/*.sql"]\n',
    );
    await writeFile(
      join(root, "db/custom-schemas/01_app.sql"),
      "create table public.items(id uuid);\n",
    );
    await writeFile(join(root, "src/lib/read-sets.ts"), "export {};\n");
    await writeFile(join(root, "src/lib/topics.ts"), "export {};\n");
    await writeFile(join(root, "supabase/seed.tenant.sql"), "select 1;\n");
    await writeManifest(root, [
      { path: "src/db/extra-generated.ts", hash: "abc", task: "types" },
    ]);

    const config = resolveConfig(
      {
        gen: {
          file: "src/db/generated.ts",
          readSets: ["src/lib/read-sets.ts"],
          contentMapper: true,
          powersync: { out: "powersync" },
        },
        api: {
          specs: {
            outputs: [{ format: "openapi", file: "docs/openapi.json" }],
          },
        },
        database: {
          source: { snapshot: "supabase/snapshot.json" },
          seed: {
            perTenant: "supabase/seed.tenant.sql",
            file: "supabase/seed.sql",
          },
          realtime: {
            policies: {
              from: ["src/lib/topics.ts"],
              file: "supabase/schemas/905_topics.sql",
            },
          },
        },
      },
      root,
    );

    const plan = await resolveWatchPlan(
      { config, env: {}, check: false },
      ["types", "sql", "powersync", "spec", "seed"],
      configFile,
    );

    expect(plan.configFiles).toContain(configFile);
    expect(plan.configFiles).toContain(helper);
    expect(plan.schemaFiles).toContain(
      join(root, "db/custom-schemas/01_app.sql"),
    );
    expect(plan.taskFiles).toContain(join(root, "src/lib/read-sets.ts"));
    expect(plan.taskFiles).toContain(join(root, "src/lib/topics.ts"));
    expect(plan.taskFiles).toContain(join(root, "supabase/snapshot.json"));
    expect(plan.taskFiles).toContain(join(root, "supabase/seed.tenant.sql"));
    expect(plan.outputFiles).toContain(join(root, "powersync/schema.ts"));
    expect(plan.outputFiles).toContain(join(root, "docs/openapi.json"));
    expect(plan.outputFiles).toContain(join(root, "supabase/seed.sql"));
    expect(plan.outputFiles).toContain(join(root, "src/db/extra-generated.ts"));
    expect(missingOutputs(plan.outputFiles)).toContain(
      join(root, "src/db/generated.ts"),
    );
  });

  it("ignores self-writes during writes and the settle window, then resumes watching", async () => {
    let clock = 1000;
    const guard = createSelfWriteGuard(root, 200, () => clock);
    const target = join(root, "src/db/generated.ts");

    expect(guard.shouldIgnore(join(root, MANIFEST_FILE))).toBe(true);
    expect(guard.shouldIgnore(join(root, "src/db/generated.ts.tmp"))).toBe(
      true,
    );
    expect(guard.shouldIgnore(target)).toBe(false);

    guard.beginWrite();

    expect(guard.shouldIgnore(target)).toBe(true);

    guard.record([target]);
    guard.endWrite();

    expect(guard.shouldIgnore(target)).toBe(true);

    clock += 250;

    expect(guard.shouldIgnore(target)).toBe(false);
  });

  it("does not wake fileWaker on ignored self-writes", async () => {
    const dir = join(root, "watched");
    await mkdir(dir, { recursive: true });
    const selfFile = join(dir, "generated.ts");
    const externalFile = join(dir, "user.sql");
    await writeFile(selfFile, "export const self = 0;\n");
    await sleep(100, undefined);

    const waker = fileWaker([dir], undefined, {
      ignore: (eventPath) => eventPath === selfFile,
    });

    try {
      let woke = false;

      const waiting = waker.wait(300).then(() => {
        woke = true;
      });

      await sleep(30, undefined);
      await writeFile(selfFile, "export const self = 1;\n");
      await sleep(160, undefined);

      expect(woke).toBe(false);

      await waiting;

      const started = performance.now();
      const externalWait = waker.wait(5000);
      await sleep(30, undefined);
      await writeFile(externalFile, "select 1;\n");
      await externalWait;

      expect(performance.now() - started).toBeLessThan(2000);
    } finally {
      waker.close();
    }
  });

  it("reloads config when an imported config helper changes", async () => {
    const configFile = join(root, "better-supabase.config.ts");
    const helper = join(root, "helper.ts");
    await writeFile(configFile, "import './helper.ts';\nexport default {};\n");
    await writeFile(helper, "export const x = 1;\n");

    const controller = new AbortController();
    let reloads = 0;
    let ticks = 0;

    await watchLoop({
      interval: 10,
      context: {
        configFile,
        emit: () => undefined,
        reloadConfig: () => Promise.resolve(resolveConfig({}, root)),
        signal: controller.signal,
      },
      configFiles: () => [configFile, helper],
      reload: () => {
        reloads += 1;
      },
      tick: async () => {
        ticks += 1;

        if (ticks === 1) {
          await writeFile(helper, "export const x = 2;\n");
          await utimes(helper, new Date(0), new Date(Date.now() + 5000));
        } else {
          controller.abort();
        }
      },
    });

    expect(reloads).toBe(1);
  });

  it("rejects unknown or empty --only task lists and invalid intervals", async () => {
    const unknown = await run(["dev", "--only", "nope", "--cwd", root]);

    expect(unknown.code).toBe(2);
    expect(unknown.stderr).toMatch(/Unknown gen task/);

    const empty = await run(["dev", "--only", "", "--cwd", root]);

    expect(empty.code).toBe(2);
    expect(empty.stderr).toMatch(/--only/);

    const badInterval = await run(["dev", "--interval", "0", "--cwd", root]);

    expect(badInterval.code).toBe(2);
    expect(badInterval.stderr).toMatch(/interval/i);

    const onlyCompletions = await run([
      "__complete",
      "--",
      "dev",
      "--only",
      "",
    ]);

    expect(onlyCompletions.stdout).toContain("types");
  });

  it("tracks replaceable SQL outputs (default and custom prefixes) and excludes migrations, secrets and hand-written files", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/schemas/01_app.sql"),
      "create table public.items(id uuid primary key);\n",
    );
    await writeFile(
      join(root, "supabase/schemas/module_001_tags.sql"),
      "-- @bsb-block tags@1 managed\nselect 1;\n",
    );
    await writeFile(
      join(root, "supabase/migrations/20260101000000_init.sql"),
      "create table public.migrated(id uuid);\n",
    );
    await writeFile(join(root, ".env.local"), "SUPABASE_SECRET_KEY=secret\n");

    const customConfig = resolveConfig(
      {
        blocks: ["tags"],
        database: {
          sql: { prefix: "module" },
          realtime: {
            policies: {
              from: ["src/lib/topics.ts"],
              file: "supabase/schemas/905_topics.sql",
            },
          },
        },
      },
      root,
    );

    const plan = await resolveWatchPlan(
      { config: customConfig, env: {}, check: false },
      ["sql"],
      undefined,
      new Set([
        join(root, "supabase/migrations/20260101000000_init.sql"),
        join(root, ".env.local"),
      ]),
    );

    // Custom-prefix generated SQL is excluded from watched schema inputs and
    // tracked as an expected replaceable output.
    expect(plan.schemaFiles).toContain(
      join(root, "supabase/schemas/01_app.sql"),
    );
    expect(plan.schemaFiles).not.toContain(
      join(root, "supabase/schemas/module_001_tags.sql"),
    );
    expect(
      plan.outputFiles.some(
        (file) =>
          file.endsWith("/supabase/schemas/module_001_tags.sql") ||
          file.includes("/supabase/schemas/module_"),
      ),
    ).toBe(true);
    expect(plan.outputFiles).toContain(
      join(root, "supabase/schemas/905_topics.sql"),
    );
    // Migrations, secrets, and hand-written files are never tracked as replaceable outputs.
    expect(plan.outputFiles).not.toContain(
      join(root, "supabase/migrations/20260101000000_init.sql"),
    );
    expect(plan.outputFiles).not.toContain(join(root, ".env.local"));
    expect(plan.outputFiles).not.toContain(
      join(root, "supabase/schemas/01_app.sql"),
    );
  });

  it("regenerates deleted replaceable SQL outputs for default and custom prefixes and reloads config without a self-write loop", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(
      join(root, "supabase/schemas/01_app.sql"),
      "create table public.items(id uuid primary key);\n",
    );

    const configFile = join(root, "better-supabase.config.ts");

    await writeFile(
      configFile,
      `export default {
  blocks: ["tags"],
};\n`,
    );

    const defaultSqlPath = join(
      root,
      "supabase/schemas/900_better_supabase_059_tags.sql",
    );

    const customSqlPath = join(root, "supabase/schemas/module_059_tags.sql");

    const waitUntil = async (
      predicate: () => boolean,
      timeoutMs = 5000,
    ): Promise<void> => {
      const deadline = Date.now() + timeoutMs;

      while (!predicate()) {
        if (Date.now() > deadline) {
          throw new Error("Timed out waiting for dev watch condition");
        }

        await sleep(25, undefined);
      }
    };

    const controller = new AbortController();
    const stdoutChunks: string[] = [];
    const stderrChunks: string[] = [];

    const running = run(
      ["dev", "--only", "sql", "--interval", "30", "--cwd", root],
      {
        signal: controller.signal,
        io: {
          stdout: (chunk) => stdoutChunks.push(chunk),
          stderr: (chunk) => stderrChunks.push(chunk),
        },
      },
    );

    try {
      // 1. Initial output is created with the default prefix and Ready is logged.
      await waitUntil(
        () =>
          existsSync(defaultSqlPath) && stderrChunks.join("").includes("Ready"),
      );

      const initialRuns = stdoutChunks.length;
      await sleep(140, undefined);

      // No self-write loop on idle ticks.
      expect(stdoutChunks).toHaveLength(initialRuns);

      // 2. Deleting the default-prefix SQL output triggers regeneration once.
      await rm(defaultSqlPath);
      await waitUntil(
        () => existsSync(defaultSqlPath) && stdoutChunks.length > initialRuns,
      );
      const afterDefaultRegen = stdoutChunks.length;

      expect(afterDefaultRegen).toBe(initialRuns + 1);

      await sleep(140, undefined);

      expect(stdoutChunks).toHaveLength(afterDefaultRegen);

      // 3. Reloading config to CentraKit's custom `module` prefix writes the new output.
      await writeFile(
        configFile,
        `export default {
  blocks: ["tags"],
  database: {
    sql: { prefix: "module" },
  },
};\n`,
      );
      await utimes(configFile, new Date(0), new Date(Date.now() + 5000));
      await waitUntil(
        () =>
          existsSync(customSqlPath) && stdoutChunks.length > afterDefaultRegen,
      );
      const afterReload = stdoutChunks.length;
      await sleep(140, undefined);

      expect(stdoutChunks).toHaveLength(afterReload);

      // 4. Deleting the custom-prefix SQL output regenerates it without looping.
      await rm(customSqlPath);
      await waitUntil(
        () => existsSync(customSqlPath) && stdoutChunks.length > afterReload,
      );
      const afterCustomRegen = stdoutChunks.length;

      expect(afterCustomRegen).toBe(afterReload + 1);

      await sleep(140, undefined);

      expect(stdoutChunks).toHaveLength(afterCustomRegen);

      // Hand-written SQL file stayed untouched throughout.
      expect(
        await readFile(join(root, "supabase/schemas/01_app.sql"), "utf-8"),
      ).toBe("create table public.items(id uuid primary key);\n");
    } finally {
      controller.abort();
    }

    const result = await running;

    expect(result.code).toBe(0);
  });

  it("never writes project state during sql --check or --dry-run", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(
      join(root, "better-supabase.config.ts"),
      `export default {
  blocks: ["tags"],
  database: {
    sql: { prefix: "module" },
  },
};\n`,
    );

    const checkResult = await run([
      "gen",
      "--only",
      "sql",
      "--check",
      "--cwd",
      root,
    ]);

    expect(checkResult.code).toBe(1);
    expect(existsSync(join(root, "supabase/schemas/module_059_tags.sql"))).toBe(
      false,
    );
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);

    const dryResult = await run([
      "gen",
      "--only",
      "sql",
      "--dry-run",
      "--cwd",
      root,
    ]);

    expect(dryResult.code).toBe(0);
    expect(existsSync(join(root, "supabase/schemas/module_059_tags.sql"))).toBe(
      false,
    );
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);
  });
});
