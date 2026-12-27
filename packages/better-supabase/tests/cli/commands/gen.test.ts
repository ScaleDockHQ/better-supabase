import { existsSync } from "node:fs";
import {
  chmod,
  mkdir,
  mkdtemp,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type {
  ResolveInput,
  Generator,
  GeneratorModel,
} from "../../../src/config/index.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { schemaStampPath } from "../../../src/cli/content-mapper.ts";
import { GENERATED_HEADER } from "../../../src/cli/gen/emit.ts";
import { MANIFEST_FILE, getManifest } from "../../../src/cli/gen/manifest.ts";
import {
  MAPPER_FILE_CONTENTS,
  renderFiles,
} from "../../../src/cli/gen/render.ts";
import { runGen as runGenUnchecked } from "../../../src/cli/gen/run.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import {
  defineGenerator,
  relativeImport,
} from "../../../src/generators/kit.ts";
import { checkingData } from "../data-validator.ts";
import { snapshotFixture as fixture } from "../fixtures/library.ts";

const runGen = checkingData("gen", runGenUnchecked);

const src = resolve(import.meta.dirname, "../../../src");
const fixtures = resolve(import.meta.dirname, "../../fixtures");
const snapshot = await parseSnapshot(fixture);

const READ_SETS = `import { createSupabase } from ${JSON.stringify(join(src, "core/define.ts"))};
import { defineReadSet } from ${JSON.stringify(join(src, "core/read-set.ts"))};
import { schema } from ${JSON.stringify(join(fixtures, "generated-camel.ts"))};

export const chrome = defineReadSet(createSupabase(schema), "chrome", { params: { organizationId: "uuid" } }, (s, p) => ({
  customers: s.customers.count({ where: { organizationId: p.organizationId } }),
}));
`;

const READ_SET_FILE = "supabase/schemas/900_better_supabase_014_read_sets.sql";

describe("gen", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-gen-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const configure = (config: ResolveInput) =>
    resolveConfig(
      {
        ...config,
        gen: {
          casing: "camel",
          file: "src/db/generated.ts",
          // The single-module layout keeps the file lists below short.
          tableModules: false,
          blockModules: false,
          ...config.gen,
        },
      },
      root,
    );

  it("runs configured generators with root-relative import paths", async () => {
    const seen: string[] = [];

    const tables: Generator = defineGenerator({
      name: "tables",
      version: "1.0.0",
      generate: (input) => {
        seen.push(
          relativeImport("src/db/tables.ts", "src/db/generated.ts"),
          input.config.output,
        );

        return [
          {
            path: "src/db/tables.ts",
            contents: `${Object.keys(input.meta.tables).toSorted().join("\n")}\n`,
          },
        ];
      },
    });

    const config = configure({ gen: { generators: [tables] } });
    const files = await renderFiles(config, snapshot);

    expect(files.map((file) => file.path)).toEqual([
      "src/db/database.types.ts",
      "src/db/generated.ts",
      "src/db/contract.json",
      "src/db/contract.objects.json",
      "src/db/contract.js",
      "src/db/contract.d.ts",
      "src/db/tables.ts",
    ]);
    expect(seen).toEqual(["./generated.ts", "src/db/generated.ts"]);
    expect(files[6]!.contents).toContain("customers\n");
  });

  it("refuses generator files outside the root or on another file's path, naming the generator", async () => {
    const writing = (name: string, path: string): Generator =>
      defineGenerator({
        name,
        version: "1.0.0",
        generate: () => [{ path, contents: "" }],
      });

    const failing = async (...generators: Generator[]) =>
      renderFiles(configure({ gen: { generators } }), snapshot).then(
        () => "rendered",
        (error: unknown) => (error instanceof Error ? error.message : ""),
      );

    expect(await failing(writing("escape", "../outside.ts"))).toBe(
      'generator "escape" wrote ../outside.ts, which is outside the project root',
    );
    expect(await failing(writing("absolute", "/tmp/outside.ts"))).toBe(
      'generator "absolute" wrote /tmp/outside.ts, which is outside the project root',
    );
    expect(await failing(writing("core", "src/db/generated.ts"))).toBe(
      'generator "core" wrote src/db/generated.ts, which better-supabase gen writes',
    );
    expect(
      await failing(writing("a", "src/x.ts"), writing("b", "./src/x.ts")),
    ).toBe('generator "b" wrote ./src/x.ts, which generator "a" also writes');
    expect(
      await failing(
        defineGenerator({
          name: "broken",
          version: "1.0.0",
          generate: () => {
            throw new Error("no tables");
          },
        }),
      ),
    ).toBe('generator "broken" failed: no tables');
  });

  it("imports JSON column types per file, in code point order", async () => {
    const config = configure({
      gen: {
        json: {
          "notes.attachments": { import: "src/types/notes.ts#Attachments" },
          "customers.metadata": { import: "src/types/Customer.ts#Metadata" },
        },
      },
    });

    const [, main] = await renderFiles(config, snapshot);

    const imports = main!.contents
      .split("\n")
      .filter(
        (line) =>
          line.startsWith("import type { Attachments }") ||
          line.startsWith("import type { Metadata }"),
      );

    expect(imports).toEqual([
      'import type { Metadata } from "../types/Customer.ts";',
      'import type { Attachments } from "../types/notes.ts";',
    ]);
  });

  it("writes the read-sets module after the generated one and checks it for drift", async () => {
    await mkdir(join(root, "src"), { recursive: true });
    await writeFile(join(root, "src/read-sets.ts"), READ_SETS);
    const config = configure({ gen: { readSets: ["src/read-sets.ts"] } });

    const gen = (check: boolean) =>
      runGen({ config, env: {}, check, snapshot });

    const first = await gen(false);

    expect(first.code).toBe(0);
    expect(first.output).toMatch(
      new RegExp(
        `^Created src/db/database.types.ts\\nCreated src/db/generated.ts\\nCreated src/db/contract.json\\nCreated src/db/contract.objects.json\\nCreated src/db/contract.js\\nCreated src/db/contract.d.ts\\nCreated ${READ_SET_FILE}\\nGenerated \\d+ tables.(\\nNotice: [^\\n]*)*$`,
      ),
    );

    const sql = await readFile(join(root, READ_SET_FILE), "utf-8");

    expect(sql).toContain(
      "create or replace function public.rs_chrome(p jsonb)",
    );

    expect(await gen(true)).toEqual({
      code: 0,
      data: { stale: [], leftovers: [], upToDate: true, warnings: [] },
      output: expect.stringMatching(
        /^Generated files are up to date \(7\)\.(\nNotice: [^\n]*)*$/u,
      ),
    });
    expect((await gen(false)).output).toMatch(
      /^No changes \(\d+ tables\)\.(\nNotice: [^\n]*)*$/u,
    );

    await writeFile(
      join(root, READ_SET_FILE),
      sql.replace("rs_chrome", "rs_other"),
    );
    const stale = await gen(true);

    expect(stale).toMatchObject({
      code: 1,
      error: `Generated files are out of date:\n  ${READ_SET_FILE}\nRun \`better-supabase gen\`.`,
    });
    expect(stale.output).toContain(
      "-create or replace function public.rs_other(p jsonb)\n+create or replace function public.rs_chrome(p jsonb)",
    );
  });

  it("writes the read-sets module into an sql.dir outside the project", async () => {
    const app = join(root, "app");
    await mkdir(join(app, "src"), { recursive: true });
    await writeFile(join(app, "src/read-sets.ts"), READ_SETS);

    const config = resolveConfig(
      {
        gen: {
          casing: "camel",
          file: "src/db/generated.ts",
          readSets: ["src/read-sets.ts"],
        },
        database: { sql: { dir: "../stack/schemas" } },
      },
      app,
    );

    const result = await runGen({ config, env: {}, check: false, snapshot });

    expect(result.code).toBe(0);
    expect(
      await readFile(
        join(root, "stack/schemas/900_better_supabase_014_read_sets.sql"),
        "utf-8",
      ),
    ).toContain("create or replace function public.rs_chrome(p jsonb)");
    expect(
      (await runGen({ config, env: {}, check: true, snapshot })).code,
    ).toBe(0);
  });

  it("writes the read sets into a migration under the migrations workflow", async () => {
    await mkdir(join(root, "src"), { recursive: true });
    await writeFile(join(root, "src/read-sets.ts"), READ_SETS);

    const config = configure({
      gen: { readSets: ["src/read-sets.ts"] },
      database: { sql: { workflow: "migrations" } },
    });

    const gen = (check: boolean) =>
      runGen({ config, env: {}, check, snapshot });

    const first = await gen(false);

    const path =
      /supabase\/migrations\/\d{14}_better_supabase_read_sets_[0-9a-f]{8}\.sql/.exec(
        first.output ?? "",
      )?.[0];

    expect(path).toBeDefined();
    expect(existsSync(join(root, READ_SET_FILE))).toBe(false);
    expect(await readFile(join(root, path!), "utf-8")).toContain(
      "create or replace function public.rs_chrome(p jsonb)",
    );
    expect((await gen(true)).code).toBe(0);
    expect((await gen(false)).output).toMatch(
      /^No changes \(\d+ tables\)\.(\nNotice: [^\n]*)*$/u,
    );
    expect(existsSync(join(root, path!))).toBe(true);

    await writeFile(join(root, path!), "-- emptied\n");

    expect(await gen(true)).toMatchObject({
      code: 1,
      error: `Generated files are out of date:\n  ${path!}\nRun \`better-supabase gen\`.`,
    });
  });

  it("writes the read-sets module next to tenant-scoped app tables", async () => {
    await mkdir(join(root, "src"), { recursive: true });
    await writeFile(join(root, "src/read-sets.ts"), READ_SETS);

    const config = configure({
      gen: { readSets: ["src/read-sets.ts"] },
      blocks: { memberships: {} },
      appTables: { projects: { columns: { name: { type: "text" } } } },
    });

    const result = await runGen({ config, env: {}, check: false, snapshot });

    expect(result.code).toBe(0);
    expect(await readFile(join(root, READ_SET_FILE), "utf-8")).toContain(
      "create or replace function public.rs_chrome(p jsonb)",
    );
  });

  it("gives generators a frozen model with the column types gen wrote", async () => {
    let model: GeneratorModel | undefined;

    const config = configure({
      gen: {
        json: { "customers.metadata": { type: "{ tier: string }" } },
        generators: [
          {
            apiVersion: 3,
            version: "1.0.0",
            name: "spy",
            generate: (input) => {
              model = input.model;

              return [];
            },
          },
        ],
      },
    });

    await renderFiles(config, snapshot);
    const customers = model?.tables.find((table) => table.name === "customers");

    expect(customers?.key).toBe("customers");
    expect(
      customers?.columns.find((column) => column.db === "metadata"),
    ).toMatchObject({
      app: "metadata",
      tsType: "{ tier: string }",
      json: true,
    });
    expect(
      customers?.columns.find((column) => column.db === "organization_id")?.app,
    ).toBe("organizationId");
    expect(Object.isFrozen(model)).toBe(true);
    expect(Object.isFrozen(customers?.columns[0])).toBe(true);
  });

  it("refuses a generator that targets an unknown API version", () => {
    const future = {
      apiVersion: 4,
      name: "future",
      version: "1.0.0",
      generate: () => [],
    } as unknown as Generator;

    expect(() => configure({ gen: { generators: [future] } })).toThrow(
      'generator "future" targets generator API 4',
    );
  });

  it("refuses two generators that provide the validators", async () => {
    const validators = (name: string): Generator =>
      defineGenerator({
        name,
        version: "1.0.0",
        provides: ["validators"],
        generate: () => [{ path: `src/db/${name}.ts`, contents: "" }],
      });

    await expect(
      renderFiles(
        configure({ gen: { generators: [validators("a"), validators("b")] } }),
        snapshot,
      ),
    ).rejects.toThrow(
      'generators "a" and "b" both provide "validators"; configure one of them',
    );
  });

  it("warns about tables and json entries that match nothing", async () => {
    const result = await runGen({
      config: configure({
        gen: {
          tables: { ghosts: { exclude: true }, customers: { casing: "snake" } },
          json: {
            "customers.name": { type: "string" },
            "ghosts.data": { type: "string" },
            "customers.metadata": { type: "{ tier: string }" },
          },
        },
      }),
      env: {},
      check: false,
      snapshot,
    });

    expect(result.data).toMatchObject({
      warnings: [
        expect.stringContaining('tables["ghosts"]: no table by that name'),
        expect.stringContaining('json["customers.name"]: no json or jsonb'),
        expect.stringContaining('json["ghosts.data"]'),
      ],
    });
    expect(result.output).toContain('\nWarning: tables["ghosts"]');
  });

  it("removes files an earlier gen wrote and this one doesn't, and reports them with --check", async () => {
    const extra: Generator = defineGenerator({
      name: "extra",
      version: "1.0.0",
      generate: () => [{ path: "src/db/extra.ts", contents: "x\n" }],
    });

    await runGen({
      config: configure({ gen: { generators: [extra] } }),
      env: {},
      check: false,
      snapshot,
    });
    await writeFile(join(root, "src/db/mine.ts"), "hand written\n");

    const check = await runGen({
      config: configure({}),
      env: {},
      check: true,
      snapshot,
    });

    expect(check.code).toBe(1);
    expect(check.error).toBe(
      "Generated files are out of date:\n  src/db/extra.ts (no longer generated)\nRun `better-supabase gen`.",
    );

    const written = await runGen({
      config: configure({}),
      env: {},
      check: false,
      snapshot,
    });

    expect(written.output).toContain("Removed src/db/extra.ts");
    expect(existsSync(join(root, "src/db/extra.ts"))).toBe(false);
    expect(existsSync(join(root, "src/db/mine.ts"))).toBe(true);
    expect(
      (await runGen({ config: configure({}), env: {}, check: true, snapshot }))
        .code,
    ).toBe(0);
  });

  // EX-1115: CI starts without the manifest, so a leftover only the manifest
  // knew about passed there and failed locally.
  it("reports a file with gen's header that this run doesn't write, without a manifest", async () => {
    await runGen({ config: configure({}), env: {}, check: false, snapshot });
    await rm(join(root, "node_modules"), { recursive: true, force: true });
    await writeFile(
      join(root, "src/db/orphan.ts"),
      `${GENERATED_HEADER}\n\nexport const orphan = 1;\n`,
    );
    await writeFile(join(root, "src/db/mine.ts"), "hand written\n");

    const check = await runGen({
      config: configure({}),
      env: {},
      check: true,
      snapshot,
    });

    expect(check.error).toBe(
      "Generated files are out of date:\n  src/db/orphan.ts (no longer generated)\nRun `better-supabase gen`.",
    );

    await runGen({ config: configure({}), env: {}, check: false, snapshot });

    expect(existsSync(join(root, "src/db/orphan.ts"))).toBe(false);
    expect(existsSync(join(root, "src/db/mine.ts"))).toBe(true);
  });

  it("treats files checked out with CRLF line endings as up to date", async () => {
    const config = configure({});
    await runGen({ config, env: {}, check: false, snapshot });
    const files = await renderFiles(config, snapshot);

    for (const file of files) {
      await writeFile(
        join(root, file.path),
        file.contents.replaceAll("\n", "\r\n"),
      );
    }

    const check = await runGen({ config, env: {}, check: true, snapshot });

    expect(check.code).toBe(0);

    const again = await runGen({ config, env: {}, check: false, snapshot });

    expect(again.output).toMatch(/^No changes/);
    expect(await readFile(join(root, files[1]!.path), "utf-8")).toContain(
      "\r\n",
    );
  });

  it("switches to the content mapper, removing database.types.ts and stamping the schema", async () => {
    await runGen({ config: configure({}), env: {}, check: false, snapshot });

    const mapper = configure({ gen: { contentMapper: true } });

    const written = await runGen({
      config: mapper,
      env: {},
      check: false,
      snapshot,
    });

    expect(written.output).toContain("Removed src/db/database.types.ts");
    expect(existsSync(join(root, "src/db/database.types.ts"))).toBe(false);
    expect(await readFile(join(root, "src/db/schema.bsb"), "utf-8")).toBe(
      MAPPER_FILE_CONTENTS,
    );
    expect(
      await readFile(join(root, "src/db/generated.ts"), "utf-8"),
    ).toContain('export type * from "./schema.bsb";');

    const stamp = schemaStampPath(root, mapper.output);
    const key = await readFile(stamp, "utf-8");

    await rm(stamp);
    await runGen({ config: mapper, env: {}, check: false, snapshot });

    expect(existsSync(stamp)).toBe(false);

    await runGen({
      config: configure({ gen: { contentMapper: true, casing: "snake" } }),
      env: {},
      check: false,
      snapshot,
    });

    expect(await readFile(stamp, "utf-8")).not.toBe(key);
    expect(
      (await runGen({ config: mapper, env: {}, check: true, snapshot })).code,
    ).toBe(1);
  });

  it("writes the mapper-mode files when the cache and the stamp can't be written", async () => {
    await writeFile(join(root, "node_modules"), "");

    const mapper = configure({ gen: { contentMapper: true } });

    const written = await runGen({
      config: mapper,
      env: {},
      check: false,
      snapshot,
      configFile: join(root, "missing.config.ts"),
    });

    expect(written.code).toBe(0);
    expect(existsSync(join(root, "src/db/schema.bsb"))).toBe(true);
    expect(existsSync(schemaStampPath(root, mapper.output))).toBe(false);
  });

  it("reports missing files with --check", async () => {
    const result = await runGen({
      config: configure({}),
      env: {},
      check: true,
      snapshot,
    });

    expect(result.error).toBe(
      "Generated files are out of date:\n  src/db/database.types.ts\n  src/db/generated.ts\n  src/db/contract.json\n  src/db/contract.objects.json\n  src/db/contract.js\n  src/db/contract.d.ts\nRun `better-supabase gen`.",
    );
  });

  it("exposes staged generated modules to read-set imports in dry-run, check and write modes", async () => {
    await mkdir(join(root, "src"), { recursive: true });
    await mkdir(join(root, "node_modules"), { recursive: true });
    await symlink(
      resolve(import.meta.dirname, "../../.."),
      join(root, "node_modules/better-supabase"),
      "dir",
    );
    await writeFile(
      join(root, "src/read-sets.ts"),
      `import { createSupabase } from ${JSON.stringify(join(src, "core/define.ts"))};
import { defineReadSet } from ${JSON.stringify(join(src, "core/read-set.ts"))};
import { schema } from "./db/generated.ts";

export const chrome = defineReadSet(createSupabase(schema), "chrome", { params: { organizationId: "uuid" } }, (s, p) => ({
  customers: s.customers.count({ where: { organizationId: p.organizationId } }),
}));
`,
    );

    const config = configure({ gen: { readSets: ["src/read-sets.ts"] } });

    const dryStaged = new Map<string, string>();

    const dry = await runGen({
      config,
      env: {},
      check: false,
      dryRun: true,
      snapshot,
      staged: dryStaged,
    });

    expect(dry.code).toBe(0);
    expect(dry.output).toContain(`Would create ${READ_SET_FILE}`);
    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(false);
    expect(existsSync(join(root, READ_SET_FILE))).toBe(false);
    expect(dryStaged.has(join(root, "src/db/generated.ts"))).toBe(true);
    expect(dryStaged.has(join(root, READ_SET_FILE))).toBe(true);

    const checkStaged = new Map<string, string>();

    const checked = await runGen({
      config,
      env: {},
      check: true,
      snapshot,
      staged: checkStaged,
    });

    expect(checked.code).toBe(1);
    expect(checked.error).toContain(READ_SET_FILE);
    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(false);
    expect(checkStaged.has(join(root, "src/db/generated.ts"))).toBe(true);
    expect(checkStaged.has(join(root, READ_SET_FILE))).toBe(true);

    const writeStaged = new Map<string, string>();

    const written = await runGen({
      config,
      env: {},
      check: false,
      snapshot,
      staged: writeStaged,
    });

    expect(written.code).toBe(0);
    expect(existsSync(join(root, READ_SET_FILE))).toBe(true);
    expect(writeStaged.has(join(root, READ_SET_FILE))).toBe(true);
  });

  it("refuses writes, obsolete removals and manifest advance atomically on conflict", async () => {
    const extra: Generator = defineGenerator({
      name: "extra",
      version: "1.0.0",
      generate: () => [
        {
          path: "src/db/extra.ts",
          contents: `${GENERATED_HEADER}\nexport const e = 1;\n`,
        },
      ],
    });

    await runGen({
      config: configure({ gen: { generators: [extra] } }),
      env: {},
      check: false,
      snapshot,
    });

    const manifestBefore = await readFile(join(root, MANIFEST_FILE), "utf-8");

    // Overwrite a generated file with hand-written code (no header) while removing `extra`.
    await writeFile(
      join(root, "src/db/generated.ts"),
      "export const hand = true;\n",
    );

    const conflicted = await runGen({
      config: configure({}),
      env: {},
      check: false,
      snapshot,
    });

    expect(conflicted.code).toBe(1);
    expect(conflicted.errorCode).toBe("file_conflict");
    // Obsolete file was NOT deleted prematurely.
    expect(existsSync(join(root, "src/db/extra.ts"))).toBe(true);
    // Hand-written file was NOT overwritten.
    expect(await readFile(join(root, "src/db/generated.ts"), "utf-8")).toBe(
      "export const hand = true;\n",
    );
    // Manifest was NOT advanced.
    expect(await readFile(join(root, MANIFEST_FILE), "utf-8")).toBe(
      manifestBefore,
    );
    expect((await getManifest(root)).entries.map((e) => e.path)).toContain(
      "src/db/extra.ts",
    );
  });

  it("leaves disk and manifest untouched when a late generator or read-set step fails", async () => {
    await mkdir(join(root, "src"), { recursive: true });
    await writeFile(
      join(root, "src/broken-read-sets.ts"),
      "export const notAReadSet = 123;\n",
    );

    await expect(
      runGen({
        config: configure({ gen: { readSets: ["src/broken-read-sets.ts"] } }),
        env: {},
        check: false,
        snapshot,
      }),
    ).rejects.toThrow(/exports no read set/);

    expect(existsSync(join(root, "src/db/generated.ts"))).toBe(false);
    expect(existsSync(join(root, "src/db/database.types.ts"))).toBe(false);
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);
  });

  it("rolls back generated files and surfaces the error when manifest publication fails", async () => {
    const first: Generator = defineGenerator({
      name: "first",
      version: "1.0.0",
      generate: () => [
        {
          path: "src/db/version.ts",
          contents: `${GENERATED_HEADER}\nexport const version = 1;\n`,
        },
        {
          path: "src/db/obsolete.ts",
          contents: `${GENERATED_HEADER}\nexport const obsolete = true;\n`,
        },
      ],
    });

    await runGen({
      config: configure({ gen: { generators: [first] } }),
      env: {},
      check: false,
      snapshot,
    });

    // Seed an unselected owner entry in the manifest so we can verify it survives
    // both a successful partial run and a failed manifest commit.
    const currentManifest = await getManifest(root);
    await writeFile(
      join(root, MANIFEST_FILE),
      `${JSON.stringify(
        {
          ...currentManifest,
          entries: [
            ...currentManifest.entries,
            { path: "openapi.json", hash: "sha256:keep", task: "spec" },
          ],
        },
        null,
        2,
      )}\n`,
    );

    const priorVersion = await readFile(
      join(root, "src/db/version.ts"),
      "utf-8",
    );

    const priorObsolete = await readFile(
      join(root, "src/db/obsolete.ts"),
      "utf-8",
    );

    // Succeeding run preserves unselected owners in the manifest.
    const second: Generator = defineGenerator({
      name: "first",
      version: "1.0.0",
      generate: () => [
        {
          path: "src/db/version.ts",
          contents: `${GENERATED_HEADER}\nexport const version = 2;\n`,
        },
      ],
    });

    const ok = await runGen({
      config: configure({ gen: { generators: [second] } }),
      env: {},
      check: false,
      snapshot,
    });

    expect(ok.code).toBe(0);
    expect(existsSync(join(root, "src/db/obsolete.ts"))).toBe(false);
    expect((await getManifest(root)).entries).toContainEqual({
      path: "openapi.json",
      hash: "sha256:keep",
      task: "spec",
    });

    // Restore obsolete.ts & version.ts = 1, then turn the manifest path into a
    // directory so renaming the staged manifest fails after generated files are
    // published — verifying full rollback and no silent swallow.
    await writeFile(join(root, "src/db/version.ts"), priorVersion);
    await writeFile(join(root, "src/db/obsolete.ts"), priorObsolete);
    await rm(join(root, MANIFEST_FILE), { force: true });
    await mkdir(join(root, MANIFEST_FILE), { recursive: true });

    const third: Generator = defineGenerator({
      name: "first",
      version: "1.0.0",
      generate: () => [
        {
          path: "src/db/version.ts",
          contents: `${GENERATED_HEADER}\nexport const version = 3;\n`,
        },
      ],
    });

    await expect(
      runGen({
        config: configure({ gen: { generators: [third] } }),
        env: {},
        check: false,
        snapshot,
      }),
    ).rejects.toThrow(/EISDIR|directory|EEXIST|EPERM|EACCES/u);

    expect(await readFile(join(root, "src/db/version.ts"), "utf-8")).toBe(
      priorVersion,
    );
    expect(await readFile(join(root, "src/db/obsolete.ts"), "utf-8")).toBe(
      priorObsolete,
    );

    // Also verify a commit-time temp-write failure on a read-only .better-supabase
    // folder preserves prior generated files and unselected manifest owners.
    await rm(join(root, MANIFEST_FILE), { recursive: true, force: true });
    await writeFile(
      join(root, MANIFEST_FILE),
      `${JSON.stringify(
        {
          version: 2,
          entries: [
            { path: "openapi.json", hash: "sha256:keep", task: "spec" },
          ],
        },
        null,
        2,
      )}\n`,
    );

    const manifestDir = join(root, ".better-supabase");
    await chmod(manifestDir, 0o555);

    try {
      await expect(
        runGen({
          config: configure({ gen: { generators: [third] } }),
          env: {},
          check: false,
          snapshot,
        }),
      ).rejects.toThrow(/EACCES|EPERM|permission/u);
    } finally {
      await chmod(manifestDir, 0o755);
    }

    expect(await readFile(join(root, "src/db/version.ts"), "utf-8")).toBe(
      priorVersion,
    );
    expect((await getManifest(root)).entries).toEqual([
      { path: "openapi.json", hash: "sha256:keep", task: "spec" },
    ]);
  });

  it("never writes the project manifest during --check, --dry-run, or isolated runs", async () => {
    const checkResult = await runGen({
      config: configure({}),
      env: {},
      check: true,
      snapshot,
    });

    expect(checkResult.code).toBe(1);
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);

    const dryResult = await runGen({
      config: configure({}),
      env: {},
      check: false,
      dryRun: true,
      snapshot,
    });

    expect(dryResult.code).toBe(0);
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);

    const isolatedResult = await runGen({
      config: configure({}),
      env: {},
      check: false,
      isolated: true,
      snapshot,
    });

    expect(isolatedResult.code).toBe(0);
    expect(existsSync(join(root, MANIFEST_FILE))).toBe(false);
  });
});
