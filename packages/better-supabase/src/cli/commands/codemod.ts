import { readdir, readFile, stat } from "node:fs/promises";
import { extname, join, relative, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { AnyCommand, CliOptions } from "../core/command.ts";
import type { FilePlan, PlannedFile } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { Paint } from "../style.ts";
import type { ProjectSymbols } from "../typescript-symbols/index.ts";

import { applyCodemod, CODEMODS } from "../codemod.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import {
  applyPlan,
  changedFiles,
  changeLines,
  planResult,
} from "../core/files.ts";
import { commandMeta } from "../core/manifest.ts";
import { writtenByBlocks } from "../sql-layout.ts";
import { plain } from "../style.ts";
import { openSymbolTier } from "../typescript-symbols/index.ts";

const CODEMOD_ARGS = {
  path: {
    type: "positional",
    required: false,
    variadic: true,
    description: "Files or directories to rewrite (default: the project)",
  },
  "dry-run": {
    type: "boolean",
    description: "Show the changes without writing them",
  },
  check: {
    type: "boolean",
    description: "Write nothing; exit 1 with a diff when a file would change",
  },
  table: {
    type: "string",
    description: "adopt-names: the table to rename, as <block>.<table>",
  },
} as const;

/** `_` is the codemod name, then the paths. */
export type CodemodOptions = CliOptions<typeof CODEMOD_ARGS>;

const SOURCE_EXTENSIONS: ReadonlySet<string> = new Set([
  ".ts",
  ".tsx",
  ".mts",
  ".cts",
  ".js",
  ".jsx",
  ".mjs",
  ".cjs",
]);

const SKIPPED_DIRS: ReadonlySet<string> = new Set([
  "node_modules",
  ".git",
  ".next",
  ".turbo",
  ".vercel",
  "dist",
  "build",
  "coverage",
]);

/**
 * Source files under `path`, skipping dependencies, build output, nested
 * checkouts (a folder with its own `.git`, such as a linked worktree) and
 * `.d.ts` files.
 */
async function sourceFiles(path: string): Promise<string[]> {
  const info = await stat(path).catch(() => undefined);

  if (!info) {
    return [];
  }

  if (info.isFile()) {
    return [path];
  }

  const files: string[] = [];

  for (const entry of await readdir(path, { withFileTypes: true })) {
    const full = join(path, entry.name);

    if (entry.isDirectory()) {
      if (
        !SKIPPED_DIRS.has(entry.name) &&
        !(await stat(join(full, ".git")).catch(() => undefined))
      ) {
        files.push(...(await sourceFiles(full)));
      }
    } else if (
      SOURCE_EXTENSIONS.has(extname(entry.name)) &&
      !entry.name.endsWith(".d.ts")
    ) {
      files.push(full);
    }
  }

  return files.toSorted();
}

/**
 * The project's `.sql` files under `supabase/`, with their text. Files the
 * blocks wrote (`@bsb-block` modules, data and tests) stay out: `upgrade`
 * rewrites them, so a codemod neither reads their names nor edits them.
 */
async function projectSqlFiles(
  root: string,
): Promise<{ path: string; text: string }[]> {
  const base = resolve(root, "supabase");

  const entries = await readdir(base, {
    recursive: true,
    withFileTypes: true,
  }).catch(() => []);

  const sources = await Promise.all(
    entries
      .filter((entry) => entry.isFile() && entry.name.endsWith(".sql"))
      .map(async (entry) => {
        const path = join(entry.parentPath, entry.name);

        return { path, text: await readFile(path, "utf-8") };
      }),
  );

  return sources.filter((source) => !writtenByBlocks(source));
}

/** The codemods that edit a config value another file can declare. */
const FOLLOWING: ReadonlySet<string> = new Set(["adopt-names"]);

/** Runs `run` with the TypeScript 7.1 tier open when `name` follows imports. */
async function withSymbols<T>(
  name: string,
  root: string,
  run: (symbols: ProjectSymbols | undefined) => Promise<T>,
): Promise<T> {
  if (!FOLLOWING.has(name)) {
    return run(undefined);
  }

  const opened = await openSymbolTier(root);

  try {
    return await run(
      opened.ok ? { tier: opened.tier, root } : { skipped: opened.reason },
    );
  } finally {
    if (opened.ok) {
      opened.tier.close();
    }
  }
}

export async function runCodemod(
  config: ResolvedConfig,
  args: CodemodOptions,
  paint: Paint = plain,
  configFile?: string,
  configError?: CliError,
): Promise<CommandResult> {
  const [name, ...paths] = args._ ?? [];
  const auditTables = name === "audit-statement" ? paths : undefined;

  if (auditTables?.length === 0) {
    throw new CliError(
      "usage",
      "Name at least one table: better-supabase codemod audit-statement <schema.table>...",
    );
  }

  const names = Object.entries(CODEMODS)
    .map(([key, codemod]) => `  ${key.padEnd(5)} ${codemod.description}`)
    .join("\n");

  if (name === undefined) {
    throw new CliError("usage", `Name a codemod:\n${names}`);
  }

  const codemod = CODEMODS[name];

  if (!codemod) {
    throw new CliError(
      "usage",
      `Unknown codemod "${name}". Codemods:\n${names}`,
    );
  }

  // A codemod that reads the config can't tell what to change from the
  // default config; one that only rewrites text is how a user fixes the config.
  if (codemod.project !== undefined && configError !== undefined) {
    throw new CliError("config_invalid", configError.message, {
      cause: configError,
    });
  }

  const roots = (auditTables ? [] : paths.length > 0 ? paths : ["."]).map(
    (path) => resolve(config.root, path),
  );

  const files = [
    ...new Set(
      (await Promise.all(roots.map((root) => sourceFiles(root)))).flat(),
    ),
  ];

  const dryRun = args["dry-run"] === true;
  const edits: PlannedFile[] = [];

  const review: { file: string; line: number; message: string }[] = [];

  for (const file of files) {
    const source = await readFile(file, "utf-8");
    const result = applyCodemod(codemod, source, file);
    const path = relative(config.root, file);

    review.push(...result.review.map((hint) => ({ file: path, ...hint })));

    if (result.text !== source) {
      edits.push({ path: file, contents: result.text, policy: "edit" });
    }
  }

  if (codemod.project !== undefined) {
    const { project: rewrite } = codemod;

    const input = {
      config,
      ...(args.table === undefined ? {} : { table: args.table }),
      ...(auditTables === undefined ? {} : { tables: auditTables }),
      sql: await projectSqlFiles(config.root),
      ...(configFile === undefined
        ? {}
        : { configFile, configText: await readFile(configFile, "utf-8") }),
    };

    const project = await withSymbols(name, config.root, (symbols) =>
      rewrite(symbols === undefined ? input : { ...input, symbols }),
    );

    for (const file of project.files) {
      const at = edits.findIndex((edit) => edit.path === file.path);

      if (at === -1) {
        edits.push(file);
      } else {
        edits[at] = file;
      }
    }

    review.push(
      ...project.review.map((hint) => ({
        file: configFile === undefined ? "" : relative(config.root, configFile),
        line: 1,
        ...hint,
      })),
    );
  }

  // `upgrade` owns the block files, so no codemod rewrites them, whatever path
  // a rewrite or an argument names.
  const planned: PlannedFile[] = [];

  for (const edit of edits) {
    const current = await readFile(edit.path, "utf-8").catch(() => undefined);

    if (
      current !== undefined &&
      edit.path.endsWith(".sql") &&
      writtenByBlocks({ path: edit.path, text: current })
    ) {
      review.push({
        file: relative(config.root, edit.path),
        line: 1,
        message:
          "A block file, which `better-supabase upgrade` rewrites. The codemod left it alone.",
      });
    } else {
      planned.push(edit);
    }
  }

  const plan: FilePlan = {
    root: config.root,
    regenerate: `better-supabase codemod ${codemod.name}`,
    files: planned,
  };

  const applied = await applyPlan(plan, args, paint);
  const changed = changedFiles(applied);

  if (applied.mode === "check" && applied.drift) {
    return planResult(plan, applied, { data: { codemod: codemod.name } });
  }

  const lines = [
    ...(applied.mode === "write" ? [] : applied.diffs),
    changed.length === 0
      ? `Nothing to change in ${String(files.length)} files.`
      : [
          ...changeLines(applied),
          `${applied.mode === "write" ? "Updated" : "Would update"} ${String(changed.length)} of ${String(files.length)} files.`,
        ].join("\n"),
  ];

  if (review.length > 0) {
    lines.push(
      "",
      "Check these by hand:",
      ...review.map(
        (hint) => `  ${hint.file}:${String(hint.line)}: ${hint.message}`,
      ),
    );
  }

  return {
    code: 0,
    output: lines.join("\n"),
    data: {
      codemod: codemod.name,
      dryRun,
      changed,
      files: applied.changes,
      review,
    },
  };
}

/** The `codemod <name>` subcommand for one codemod in `CODEMODS`. */
export function codemodCommand(name: string): AnyCommand {
  return defineCliCommand({
    meta: commandMeta(`codemod ${name}`),
    args: CODEMOD_ARGS,
    runsWithInvalidConfig: true,
    run: (args, { config, configFile, configError, paint }) =>
      runCodemod(
        config,
        { ...args, _: [name, ...args._] },
        paint,
        configFile,
        configError,
      ),
  });
}
