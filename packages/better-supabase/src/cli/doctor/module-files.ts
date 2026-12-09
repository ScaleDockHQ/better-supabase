import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { BlockSqlFile, BlockSqlLayout } from "../../sql/index.ts";
import type { DoctorContext } from "./rules.ts";

import {
  moduleFileVersion,
  PRELUDE_MODULE,
  UNSCOPED_MODULE,
} from "../../sql/index.ts";
import { migrationsDir, moduleLayoutFor } from "../sql-layout.ts";
import {
  latestMigration,
  migrationHolds,
  migrationModules,
  MODULES_SUFFIX,
} from "../sql/module-migration.ts";
import { renderBlocksCached } from "../sql/render-cache.ts";
import { accessModule } from "./app-tables.ts";
import { entitlementsModule } from "./authorization.ts";
import { permissionCatalogKeys, workflowOf } from "./shared.ts";

export interface BlockSqlFileState {
  readonly file: BlockSqlFile;
  /**
   * Where the module lives: its file, or the module migration under the
   * migrations workflow.
   */
  readonly path: string;
  /**
   * The installed text, or the rendered one when the module migration holds it
   * unchanged.
   */
  readonly current: string | undefined;
  /** The installed `@bsb-block` version (1 without one). */
  readonly installed?: number | undefined;
  /** The file's `@bsb-block` version (1 without one) is below the module's. */
  readonly behind: boolean;
}

const layouts = new WeakMap<DoctorContext, Promise<BlockSqlLayout>>();

/**
 * The layout `gen` renders the blocks with: the config with the app's mapping
 * tags, its own tables and the providers. Rules that render a block read it
 * here so they see what `gen` writes. It rejects when the config has no render,
 * such as a provider access model the provider can't back.
 */
export function generatorLayout(
  context: DoctorContext,
): Promise<BlockSqlLayout> {
  const cached = layouts.get(context);

  if (cached !== undefined) {
    return cached;
  }

  const access = accessModule(context);
  const readSets = context.readSets;

  const layout =
    access.kind === "invalid"
      ? Promise.reject(new Error(access.problem))
      : moduleLayoutFor(context.config, {
          names: context.config.blockNames,
          testsDir: context.config.sql.testsDir,
          readSets:
            readSets === undefined || "skipped" in readSets ? [] : readSets,
          entitlementsProvider: entitlementsModule(context),
          accessProvider:
            access.kind === "provider" ? access.access : undefined,
          permissionCatalog: permissionCatalogKeys(context),
        });

  // A rule that never awaits it must not leave an unhandled rejection.
  layout.catch(() => undefined);
  layouts.set(context, layout);

  return layout;
}

/** The `blocks` files as this release renders them, next to what is on disk. */
export async function moduleFiles(
  context: DoctorContext,
  options: { readonly keepUndeclaredColumns?: boolean } = {},
): Promise<BlockSqlFileState[]> {
  if (
    context.config.blockNames.length === 0 &&
    Object.keys(context.config.appTables).length === 0
  ) {
    return [];
  }

  // BS411 reports a provider access model the provider can't back; the module
  // can't render without it, so there is nothing to compare.
  const access = accessModule(context);

  if (access.kind === "invalid") {
    return [];
  }

  const skipped =
    context.readSets !== undefined && "skipped" in context.readSets;

  let rendered: BlockSqlFile[];

  try {
    const layout = await generatorLayout(context);

    rendered = await renderBlocksCached(
      context.config,
      context.config.blockNames,
      options.keepUndeclaredColumns === true
        ? { ...layout, keepUndeclaredColumns: true }
        : layout,
    );
  } catch {
    // A config `upgrade` refuses (such as api-keys scopes "catalog" without
    // a catalog) has no files to compare; `upgrade` reports why.
    return [];
  }

  const kept = rendered.filter(
    (file) => !(skipped && file.module === "read-sets"),
  );

  // The prelude only serves the modules that render beside it.
  const files = kept.some(
    (file) =>
      file.kind === "schema" &&
      file.module !== PRELUDE_MODULE &&
      file.module !== UNSCOPED_MODULE,
  )
    ? kept
    : kept.filter(
        (file) =>
          file.module !== PRELUDE_MODULE && file.module !== UNSCOPED_MODULE,
      );

  if (workflowOf(context) === "migrations") {
    const latest = await latestMigration(context.config, MODULES_SUFFIX);
    const versions = migrationModules(latest?.text ?? "");

    const path =
      latest?.path ??
      `${migrationsDir(context.config)}/<stamp>${MODULES_SUFFIX}`;

    return Promise.all(
      files.map(async (file): Promise<BlockSqlFileState> => {
        if (file.kind === "test") {
          return fileState(context, file);
        }

        const installed = versions.get(file.instance ?? file.module);

        return {
          file,
          path,
          installed,
          current:
            latest === undefined
              ? undefined
              : migrationHolds(latest.text, file.contents)
                ? file.contents
                : latest.text,
          behind:
            file.kind === "schema" &&
            installed !== undefined &&
            installed < (moduleFileVersion(file.contents)?.version ?? 1),
        };
      }),
    );
  }

  return Promise.all(files.map((file) => fileState(context, file)));
}

async function fileState(
  context: DoctorContext,
  file: BlockSqlFile,
): Promise<BlockSqlFileState> {
  const current = await readFile(
    resolve(context.config.root, file.path),
    "utf-8",
  ).catch(() => undefined);

  const installed =
    current === undefined
      ? undefined
      : (moduleFileVersion(current)?.version ?? 1);

  return {
    file,
    path: file.path,
    current,
    installed,
    behind:
      installed !== undefined &&
      installed < (moduleFileVersion(file.contents)?.version ?? 1),
  };
}
