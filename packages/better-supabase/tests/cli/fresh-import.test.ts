import { execFile } from "node:child_process";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import {
  getStagedFile,
  importFresh,
  withStagedFiles,
} from "../../src/cli/fresh-import.ts";

const run = promisify(execFile);

const source = pathToFileURL(
  join(import.meta.dirname, "../../src/cli/fresh-import.ts"),
).href;

describe("importFresh", () => {
  let dir: string;

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "better-supabase-fresh-"));
    await mkdir(join(dir, "node_modules/dep"), { recursive: true });
    await writeFile(
      join(dir, "node_modules/dep/package.json"),
      JSON.stringify({ name: "dep", type: "module", exports: "./index.js" }),
    );
    await writeFile(
      join(dir, "node_modules/dep/index.js"),
      "export const loads = (globalThis.depLoads = (globalThis.depLoads ?? 0) + 1);\n",
    );
    await writeFile(
      join(dir, "entry.ts"),
      'import { value } from "./value.ts";\nimport { loads } from "dep";\nexport { value, loads };\n',
    );
    await writeFile(join(dir, "value.ts"), "export const value = 1;\n");
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("loads the entry's local imports again on every call, and packages once", async () => {
    const script = `
      import { writeFileSync } from "node:fs";
      import { importFresh } from ${JSON.stringify(source)};
      const entry = ${JSON.stringify(join(dir, "entry.ts"))};
      const first = await importFresh(entry);
      writeFileSync(${JSON.stringify(join(dir, "value.ts"))}, "export const value = 2;\\n");
      const second = await importFresh(entry);
      console.log(JSON.stringify([first.value, second.value, second.loads]));
    `;

    const { stdout } = await run(
      process.execPath,
      ["--input-type=module", "--no-warnings", "-e", script],
      { cwd: dir },
    );

    expect(JSON.parse(stdout)).toEqual([1, 2, 1]);
  });

  it("imports a module's exports", async () => {
    expect(await importFresh(join(dir, "value.ts"))).toMatchObject({
      value: 1,
    });
  });

  it("handles empty staged overlays and getStagedFile outside overlays", async () => {
    expect(getStagedFile(join(dir, "entry.ts"))).toBeUndefined();

    const result = await withStagedFiles(new Map(), async () => {
      expect(getStagedFile(join(dir, "entry.ts"))).toBeUndefined();

      return "empty-ok";
    });

    expect(result).toBe("empty-ok");
  });

  it("serves nested staged overlays across ts, mts, cts, cjs, mjs, and json formats", async () => {
    const subDir = join(dir, "virtual", "nested");
    const entryPath = join(subDir, "entry.ts");
    const mtsPath = join(subDir, "helper.mts");
    const mjsPath = join(subDir, "plain.mjs");
    const jsonPath = join(subDir, "data.json");
    const tsViaJsPath = join(dir, "virtual", "shared.ts");
    const cjsPath = join(subDir, "legacy.cjs");
    const ctsPath = join(subDir, "typed.cts");

    const outerFiles = new Map<string, string>([
      [mtsPath, "export const fromMts = 'mts';\n"],
      [mjsPath, "export const fromMjs = 'mjs';\n"],
      [jsonPath, JSON.stringify({ ok: true })],
      [tsViaJsPath, "export const fromShared = 'shared';\n"],
      [cjsPath, "module.exports = { fromCjs: 'cjs' };\n"],
      [ctsPath, "const v: string = 'cts'; module.exports = { fromCts: v };\n"],
    ]);

    const innerFiles = new Map<string, string>([
      [
        entryPath,
        [
          `import { fromMts } from "./helper.mts";`,
          `import { fromMjs } from ${JSON.stringify(mjsPath)};`,
          `import data from ${JSON.stringify(pathToFileURL(jsonPath).href)} with { type: "json" };`,
          `import { fromShared } from "../shared.js";`,
          `import { value as diskValue } from "../../value.ts";`,
          `import { loads } from "dep";`,
          `export { fromMts, fromMjs, data, fromShared, diskValue, loads };`,
        ].join("\n"),
      ],
    ]);

    await withStagedFiles(outerFiles, async () => {
      expect(getStagedFile(mtsPath)).toContain("mts");

      await withStagedFiles(innerFiles, async () => {
        expect(getStagedFile(entryPath)).toContain("fromMts");
        expect(getStagedFile(mtsPath)).toContain("mts");

        const loaded = await importFresh(entryPath);

        expect(loaded).toMatchObject({
          fromMts: "mts",
          fromMjs: "mjs",
          data: { ok: true },
          fromShared: "shared",
          diskValue: 1,
        });

        const cjs = await importFresh(cjsPath);

        expect(cjs).toMatchObject({ fromCjs: "cjs" });

        const cts = await importFresh(ctsPath);

        expect(cts).toMatchObject({ fromCts: "cts" });
      });
    });

    expect(getStagedFile(entryPath)).toBeUndefined();
  });
});
