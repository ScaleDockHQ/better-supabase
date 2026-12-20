import { mkdtemp, mkdir, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { ProjectSymbols } from "../../src/cli/typescript-symbols";

import { withoutConfigPaths } from "../../src/cli/codemod-prune.ts";
import {
  ConfigDocument,
  importedValues,
} from "../../src/cli/config-document/index.ts";

const off: ProjectSymbols = { skipped: "typescript is not installed" };

async function project(files: Record<string, string>): Promise<string> {
  const root = await mkdtemp(join(tmpdir(), "bsb-follow-"));

  await mkdir(join(root, "node_modules"), { recursive: true });
  await writeFile(join(root, "package.json"), '{"type":"module"}');
  await writeFile(
    join(root, "tsconfig.json"),
    JSON.stringify({ compilerOptions: { module: "esnext", target: "esnext" } }),
  );

  for (const [name, text] of Object.entries(files)) {
    await writeFile(join(root, name), text);
  }

  return root;
}

describe("config edits across files", () => {
  const config =
    'import { shared } from "./shared.ts";\nexport default defineConfig({ blocks: shared });\n';

  it("reports the imported file when the tier is off", () => {
    const result = withoutConfigPaths(
      config,
      ["blocks.teams.columns.teams.tenant"],
      { symbols: off, configFile: "/app/config.ts" },
    );

    expect(result.text).toBe(config);
    expect(result.others).toEqual([]);
    expect(result.review.join("\n")).toContain("typescript is not installed");
  });

  it("lists the imported names of a config", () => {
    expect(importedValues(ConfigDocument.parse(config))).toEqual([
      {
        name: "shared",
        offset: config.indexOf("shared });"),
        path: ["blocks"],
      },
    ]);
  });
});

describe("config edits through the symbol tier", () => {
  const config =
    'import { shared } from "./shared.ts";\nexport default defineConfig({ blocks: shared });\n';

  const shared =
    'export const shared = {\n  teams: { columns: { teams: { tenant: "org_id" } }, options: { keep: 1 } },\n};\n';

  const stub = async (): Promise<{
    follow: { symbols: ProjectSymbols; configFile: string };
    file: string;
  }> => {
    const root = await project({ "shared.ts": shared });
    const file = join(root, "shared.ts");

    return {
      file,
      follow: {
        configFile: join(root, "config.ts"),
        symbols: {
          root,
          tier: {
            version: "7.1.0",
            references: () => [],
            declaration: () => ({
              file,
              start: shared.indexOf("export"),
              end: shared.length,
            }),
            typeOf: () => undefined,
            failure: () => undefined,
            close: () => {},
          },
        },
      },
    };
  };

  it("prunes a path from the file that declares the value", async () => {
    const { follow, file } = await stub();

    const result = withoutConfigPaths(
      config,
      ["blocks.teams.columns.teams.tenant"],
      follow,
    );

    expect(result.missed).toEqual([]);
    expect(result.text).toBe(config);
    expect(result.others.map((other) => other.file)).toEqual([file]);
    expect(result.others[0]?.text).not.toContain("tenant");
    expect(result.others[0]?.text).not.toContain("columns");
  });

  it("misses the path without the tier, as before", () => {
    const result = withoutConfigPaths(config, [
      "blocks.teams.columns.teams.tenant",
    ]);

    expect(result.missed).toEqual(["blocks.teams.columns.teams.tenant"]);
    expect(result.others).toEqual([]);
  });
});
