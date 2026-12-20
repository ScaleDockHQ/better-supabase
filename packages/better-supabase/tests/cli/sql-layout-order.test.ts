import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { schemaModulePath } from "../../src/cli/gen/emit.ts";
import {
  appSchemaTexts,
  moduleLayoutFor,
  withLayoutSession,
} from "../../src/cli/sql-layout.ts";
import { syncModules } from "../../src/cli/sql/sync.ts";
import { plain } from "../../src/cli/style.ts";
import { resolveConfig } from "../../src/config/index.ts";

vi.mock(import("node:fs/promises"), { spy: true });

describe("the files the layout reads", () => {
  let root: string;
  const schema = "supabase/schemas/010_audit.sql";
  const migration = "supabase/migrations/20260101000000_old.sql";

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-layout-order-"));
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await mkdir(join(root, "supabase/schemas"), { recursive: true });

    await writeFile(
      join(root, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = ["./schemas/*.sql"]\n',
    );

    await writeFile(
      join(root, migration),
      "select better_supabase.audit('better_supabase.api_keys', ignore => '{window_start}');\n",
    );

    await writeFile(
      join(root, schema),
      "select better_supabase.audit('better_supabase.api_keys', ignore => '{window_started_at}');\n",
    );
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it("lets the schema file, the final state, win over an older migration", async () => {
    const layout = await moduleLayoutFor(resolveConfig({}, root), {
      names: ["audit"],
    });

    expect(layout.auditedTables).toEqual([
      {
        target: "better_supabase.api_keys",
        ignore: ["window_started_at"],
        redact: [],
      },
    ]);
  });

  it("reads each input once for topics, audit and vector during SQL sync", async () => {
    const config = resolveConfig(
      {
        blocks: ["audit", "vector-search"],
        database: { sql: { workflow: "pg-delta" } },
      },
      root,
    );

    await syncModules(config, { check: true }, plain, () => new Date());

    const readsOf = (file: string) =>
      vi
        .mocked(readFile)
        .mock.calls.filter(([path]) => path === join(root, file));

    expect(readsOf(schema)).toHaveLength(1);
    expect(readsOf(migration)).toHaveLength(1);
  });

  it("isolates an overlapping layout from a probe on the same root", async () => {
    const config = resolveConfig({}, root);
    const read = () => moduleLayoutFor(config, { names: ["audit"] });
    const changed = Promise.withResolvers<void>();
    const independent = changed.promise.then(read);

    await withLayoutSession(async () => {
      const original = await read();
      await writeFile(join(root, schema), "select 1;\n");
      changed.resolve();

      expect((await independent).auditedTables?.[0]?.ignore).toEqual([
        "window_start",
      ]);
      expect((await read()).auditedTables).toEqual(original.auditedTables);
    });
  });

  it("reports a broken schema and rereads the inputs after a repair", async () => {
    const config = resolveConfig({}, root);
    const read = () => moduleLayoutFor(config, { names: ["audit"] });

    expect((await read()).auditedTables).toHaveLength(1);

    await writeFile(join(root, schema), "create table broken (;\n");

    await expect(read()).rejects.toThrow(/010_audit\.sql/);

    await writeFile(join(root, schema), "select 2;\n");
    await writeFile(join(root, migration), "select 3;\n");

    expect((await read()).auditedTables).toEqual([]);
  });

  it("does not cache a failed read for the rest of a layout session", async () => {
    const config = resolveConfig(
      { database: { sql: { workflow: "pg-delta" } } },
      root,
    );

    await withLayoutSession(async () => {
      await writeFile(join(root, schema), "create table broken (;\n");

      await expect(appSchemaTexts(config)).rejects.toThrow(/010_audit\.sql/);

      await writeFile(join(root, schema), "select 1;\n");

      expect((await appSchemaTexts(config))[0]?.text).toBe("select 1;\n");
    });
  });
});

describe("schemaModulePath", () => {
  it("names the server schema generated-schema.ts beside generated.ts and schema.ts", () => {
    expect(schemaModulePath("src/lib/supabase/generated.ts")).toBe(
      "src/lib/supabase/generated-schema.ts",
    );
    expect(schemaModulePath("src/lib/supabase/schema.ts")).toBe(
      "src/lib/supabase/generated-schema.ts",
    );
    expect(schemaModulePath("schema.ts")).toBe("generated-schema.ts");
  });
});
