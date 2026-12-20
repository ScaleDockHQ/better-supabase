import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { rememberConfigImports } from "../../../src/cli/cache/config-imports.ts";
import { formatRenderedSqlFile } from "../../../src/cli/sql/format.ts";
import { orphanedBlockFiles } from "../../../src/cli/sql/orphans.ts";
import {
  cacheOf,
  clearRenderMemory,
  renderBlocksCached,
  renderStats,
} from "../../../src/cli/sql/render-cache.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { renderBlocks } from "../../../src/sql/index.ts";

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-render-cache-"));
  clearRenderMemory();
  renderStats.fresh = 0;
  renderStats.memory = 0;
  renderStats.disk = 0;
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

const NAMES = ["organizations", "memberships"];

const file = (): string =>
  join(root, "node_modules/.cache/better-supabase/render-blocks.json");

const formattedFresh = async () =>
  Promise.all(
    renderBlocks(NAMES, {}).map(async (entry) =>
      entry.kind === "schema" ? formatRenderedSqlFile(entry) : entry,
    ),
  );

describe("renderBlocksCached", () => {
  it("returns the fresh output byte for byte, from memory and from disk", async () => {
    const config = resolveConfig({ blocks: {} }, root);
    const fresh = await formattedFresh();

    expect(await renderBlocksCached(config, NAMES, {})).toStrictEqual(fresh);
    expect(renderStats).toMatchObject({ fresh: 1, memory: 0, disk: 0 });

    expect(await renderBlocksCached(config, NAMES, {})).toStrictEqual(fresh);
    expect(renderStats.memory).toBe(1);

    clearRenderMemory();

    expect(await renderBlocksCached(config, NAMES, {})).toStrictEqual(fresh);
    expect(renderStats).toMatchObject({ fresh: 1, memory: 1, disk: 1 });
  });

  it("renders again when the input changes", async () => {
    const config = resolveConfig({ blocks: {} }, root);
    await renderBlocksCached(config, NAMES, {});
    await renderBlocksCached(config, ["organizations"], {});

    expect(renderStats.fresh).toBe(2);
  });

  it("renders again when a file the config imports changed", async () => {
    const config = resolveConfig({ blocks: {} }, root);

    rememberConfigImports(root, "first");
    await renderBlocksCached(config, NAMES, {});
    await renderBlocksCached(config, NAMES, {});

    expect(renderStats).toMatchObject({ fresh: 1, memory: 1 });

    rememberConfigImports(root, "second");
    await renderBlocksCached(config, NAMES, {});

    expect(renderStats.fresh).toBe(2);
  });

  it("drops a disk entry whose file no longer matches its hash", async () => {
    const config = resolveConfig({ blocks: {} }, root);
    await renderBlocksCached(config, NAMES, {});
    const text = await readFile(file(), "utf-8");
    await writeFile(file(), text.replace("create table", "create  table"));
    clearRenderMemory();
    const again = await renderBlocksCached(config, NAMES, {});

    expect(again).toStrictEqual(await formattedFresh());
    expect(renderStats.disk).toBe(0);
    expect(renderStats.fresh).toBe(2);
  });

  it("ignores an unreadable disk entry", async () => {
    const config = resolveConfig({ blocks: {} }, root);
    await renderBlocksCached(config, NAMES, {});
    await writeFile(file(), "not json");
    clearRenderMemory();
    await renderBlocksCached(config, NAMES, {});

    expect(renderStats.fresh).toBe(2);

    await writeFile(file(), JSON.stringify({ key: 1 }));
    clearRenderMemory();
    await renderBlocksCached(config, NAMES, {});

    expect(renderStats.fresh).toBe(3);
  });

  it("renders fresh and writes nothing with cache: false", async () => {
    const config = resolveConfig({ blocks: {} }, root);
    await renderBlocksCached(config, NAMES, {}, { cache: false });
    await renderBlocksCached(config, NAMES, {}, cacheOf({ "no-cache": true }));

    expect(renderStats.fresh).toBe(2);
    await expect(readFile(file(), "utf-8")).rejects.toThrow(/ENOENT/);
    expect(cacheOf({})).toStrictEqual({ cache: true });
  });

  it("supports format: false, explicit postgresMajor, and orphan scanning with non-sql/custom-prefix files", async () => {
    const config = resolveConfig({ blocks: {} }, root);

    const raw = await renderBlocksCached(
      config,
      ["organizations"],
      {},
      { format: false, postgresMajor: 16 },
    );

    expect(raw).toStrictEqual(renderBlocks(["organizations"], {}));

    const schemas = join(root, "supabase/schemas");
    const data = join(root, "supabase/better-supabase-data");
    await mkdir(join(schemas, "nested"), { recursive: true });
    await mkdir(data, { recursive: true });
    await writeFile(join(schemas, "README.md"), "ignore");
    await writeFile(join(schemas, "010_app.sql"), "-- app\nselect 1;\n");
    await writeFile(join(data, "custom_other.sql"), "-- @bsb-block-data v1\n");
    await writeFile(
      join(schemas, "nested/old.sql"),
      "-- @bsb-block old@1 managed\nselect 1;\n",
    );
    await writeFile(
      join(data, "900_better_supabase_010_old.sql"),
      "-- @bsb-block-data v1\nselect 1;\n",
    );

    const orphans = await orphanedBlockFiles(
      config,
      { dir: "supabase/schemas/", prefix: "900_better_supabase" },
      new Set<string>(),
    );

    expect(orphans).toEqual([
      "supabase/schemas/nested/old.sql",
      "supabase/better-supabase-data/900_better_supabase_010_old.sql",
    ]);
  });
});
