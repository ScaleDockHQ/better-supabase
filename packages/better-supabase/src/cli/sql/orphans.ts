import { readdir, readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlLayout } from "../../sql/index.ts";

import { CONFIG_DEFAULTS } from "../../config/index.ts";
import {
  isModuleDataFile,
  moduleDataDir,
  moduleFileVersion,
} from "../../sql/index.ts";
import { byCodePoint } from "../compare.ts";

async function walkSqlFiles(
  root: string,
  dir: string,
): Promise<readonly string[]> {
  const entries = await readdir(resolve(root, dir), {
    withFileTypes: true,
  }).catch(() => []);

  const found: string[] = [];

  for (const entry of entries.toSorted((a, b) => byCodePoint(a.name, b.name))) {
    const path = `${dir}/${entry.name}`;

    if (entry.isDirectory()) {
      found.push(...(await walkSqlFiles(root, path)));
    } else if (entry.isFile() && entry.name.endsWith(".sql")) {
      found.push(path);
    }
  }

  return found;
}

/**
 * Block schema and data files in `sql.dir` (flat or structured nested folders)
 * and the data folder that no installed block renders any more: files of a
 * removed or renamed block, or from an earlier position or layout. Only files
 * with a `@bsb-block` or `@bsb-block-data` line count, so the app's own files
 * are never listed.
 */
export async function orphanedBlockFiles(
  config: ResolvedConfig,
  sqlLayout: BlockSqlLayout,
  rendered: ReadonlySet<string>,
): Promise<string[]> {
  const prefix = sqlLayout.prefix ?? CONFIG_DEFAULTS.sql.prefix;

  const schemaDir = (sqlLayout.dir ?? CONFIG_DEFAULTS.sql.dir).replace(
    /\/$/,
    "",
  );

  const dataDir = moduleDataDir(sqlLayout);
  const dirs = [schemaDir, dataDir];
  const orphans: string[] = [];

  for (const dir of new Set(dirs)) {
    const isDataDir = dir === dataDir && dir !== schemaDir;
    const paths = await walkSqlFiles(config.root, dir);

    for (const path of paths) {
      if (rendered.has(path)) {
        continue;
      }

      const rel = path.slice(dir.length + 1);
      const isNested = rel.includes("/");

      if ((isDataDir || !isNested) && !rel.startsWith(`${prefix}_`)) {
        continue;
      }

      const text = await readFile(resolve(config.root, path), "utf-8").catch(
        () => "",
      );

      if (moduleFileVersion(text) !== undefined || isModuleDataFile(text)) {
        orphans.push(path);
      }
    }
  }

  return orphans;
}
