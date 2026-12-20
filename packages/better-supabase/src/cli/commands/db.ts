import { existsSync } from "node:fs";
import { link, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { basename, dirname, join, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { ConsentRequest } from "../core/agent.ts";
import type { AnyCommand, CliOptions } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type {
  InStackDiffOptions,
  InStackDiffResult,
  RenderedPlanFile,
} from "../in-stack-diff.ts";

import { parseRenameHints } from "../../create/index.ts";
import { openPlanCache } from "../cache/plan-store.ts";
import { databaseUrl, stdinDatabaseUrl } from "../config.ts";
import { databaseHost, isLocalDatabaseUrl } from "../core/agent.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError, errorText } from "../core/errors.ts";
import { display } from "../core/io.ts";
import { commandMeta } from "../core/manifest.ts";
import { negatedFlag } from "../core/negated.ts";
import { connect } from "../db.ts";
import { assertCliVersion, parseCliVersion, supabaseCli } from "../exec.ts";
import {
  formatMigrationFile,
  inStackDiff,
  isShadowFailure,
  migrationFiles,
  migrationVersion,
} from "../in-stack-diff.ts";
import { requirePgDelta } from "../pg-delta-only.ts";
import {
  BASELINE_ADVICE,
  BASELINE_REASON,
  platformSummary,
} from "../platform-statements.ts";
import {
  declarativeSchemasDir,
  readSupabaseConfig,
  schemaPaths,
  sqlWorkflow,
} from "../supabase-config.ts";
import { DB_URL_STDIN_ARG, STACK_ARG } from "./source-args.ts";

const ARGS = {
  file: {
    type: "positional",
    required: true,
    variadic: true,
    description: "SQL files, run in the order given",
  },
  "single-transaction": {
    type: "boolean",
    description: "Wrap every file in one transaction, so a failure keeps none",
  },
} as const;

type DbQueryFlags = CliOptions<
  typeof ARGS & typeof DB_URL_STDIN_ARG & typeof STACK_ARG
> & { readonly _: readonly string[] };

/** Runs each file as one multi-statement script and reports the files it ran. */
export async function runDbQuery(
  config: ResolvedConfig,
  args: DbQueryFlags,
  env: CliEnv,
  open: typeof connect = connect,
  dbUrl?: string,
  requireConsent: (request: ConsentRequest) => void = () => {},
): Promise<CommandResult> {
  const files = [...args._];

  if (files.length === 0) {
    throw new CliError("usage", "Pass at least one SQL file.", {
      flag: "file",
    });
  }

  const scripts: { name: string; sql: string }[] = [];

  for (const file of files) {
    const path = resolve(config.root, file);

    try {
      scripts.push({
        name: display(config.root, path),
        sql: await readFile(path, "utf-8"),
      });
    } catch (cause) {
      throw new CliError(
        "invalid_input",
        `Could not read ${file}: ${errorText(cause)}.`,
      );
    }
  }

  const url = await databaseUrl(
    config,
    env,
    dbUrl,
    args.stack ?? env.BETTER_SUPABASE_STACK,
  );

  if (!isLocalDatabaseUrl(url)) {
    requireConsent({
      effect: "database-write",
      detail: `db query runs ${String(files.length)} file(s) against ${databaseHost(url)}`,
    });
  }

  const single = args["single-transaction"] === true;
  const { client, close } = await open(url);
  const ran: string[] = [];

  try {
    if (single) {
      await client.query("begin");
    }

    for (const script of scripts) {
      try {
        await client.query(script.sql);
        ran.push(script.name);
      } catch (cause) {
        if (single) {
          await client.query("rollback");
        }

        return {
          code: 1,
          errorCode: "failed",
          error: `${script.name}: ${errorText(cause)}${single ? " (nothing was kept)" : ""}`,
          data: { ran, failed: script.name },
        };
      }
    }

    if (single) {
      await client.query("commit");
    }
  } finally {
    await close();
  }

  return {
    code: 0,
    output: ran.map((name) => `Ran ${name}`).join("\n"),
    data: { ran, singleTransaction: single },
  };
}

export const dbQueryCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db query"),
  args: { ...ARGS, ...DB_URL_STDIN_ARG, ...STACK_ARG },
  run: async (args, { config, env, io, log, requireConsent }) => {
    const dbUrl = await stdinDatabaseUrl(args["db-url-stdin"], io);

    return log.progress("Running the SQL files", () =>
      runDbQuery(config, args, env, connect, dbUrl, requireConsent),
    );
  },
});

const DIFF_ARGS = {
  file: {
    type: "string",
    alias: "f",
    description:
      "Save the diff as supabase/migrations/<timestamp>_<name>.sql instead of printing it",
    valueHint: "name",
  },
  "in-stack": {
    type: "boolean",
    description:
      "Diff inside the running stack with pg-delta's library plan, without the Supabase CLI's shadow database",
  },
  "allow-data-loss": {
    type: "boolean",
    description:
      "Write the migration even when it drops tables or columns, or changes a column type",
  },
  "allow-platform-statements": {
    type: "boolean",
    description:
      "Write the migration even when it changes default privileges, drops an extension, or grants in a schema with default grants. The in-stack shadow invents these on a Supabase stack, so by default the diff stops",
  },
  "no-strict-coverage": {
    type: "boolean",
    description:
      "Write the migration even when pg-delta finds objects it cannot manage (they stay out of it). By default the diff stops",
  },
  prove: {
    type: "boolean",
    description:
      "Apply the plan to a clone of the local stack and refuse it unless it converges and keeps the data (disconnects the stack's services for a moment)",
  },
  "allow-unproven": {
    type: "boolean",
    description:
      "With --prove, write the migration even when the stack could not be cloned for the proof. By default the diff stops",
  },
  "no-cache": {
    type: "boolean",
    description:
      "Plan with pg-delta again instead of reusing the plan cached for unchanged schema files and an unchanged stack",
  },
} as const;

type DbDiffFlags = CliOptions<typeof DIFF_ARGS & typeof STACK_ARG>;

export interface DbDiffDeps {
  readonly supabase: (
    args: readonly string[],
    root: string,
    env: CliEnv,
  ) => Promise<{
    readonly code: number;
    readonly stdout: string;
    readonly stderr: string;
  }>;
  readonly inStackDiff: (
    options: InStackDiffOptions,
  ) => Promise<InStackDiffResult>;
  readonly log: (line: string) => void;
  /** Test seam invoked immediately before linking each exclusive migration file. */
  readonly beforeWriteMigration?: (path: string) => Promise<void>;
}

const DEFAULT_DIFF_DEPS: DbDiffDeps = {
  supabase: (args, root, env) => supabaseCli(args, root, env),
  inStackDiff,
  log: () => {},
};

/** The renames recorded as `-- bsb: rename old -> new` in the migrations. */
async function renameHints(
  root: string,
  migrations: readonly string[],
): Promise<ReturnType<typeof parseRenameHints>> {
  const texts = await Promise.all(
    migrations.map((file) => readFile(join(root, file), "utf-8")),
  );

  return texts.flatMap((text) => parseRenameHints(text));
}

/**
 * The Supabase CLI's diff for the workflow. pg-delta's `declarative sync`
 * writes a migration unless `--exit-code` is set, which prints the diff and
 * exits 2 when there is one.
 */
function cliDiffCommand(
  workflow: "pg-delta" | "migra",
  name: string | undefined,
  strictCoverage: boolean,
): readonly string[] {
  const sync = [
    "db",
    "schema",
    "declarative",
    "sync",
    "--no-apply",
    ...(strictCoverage ? ["--strict-coverage"] : []),
  ];

  switch (workflow) {
    case "pg-delta": {
      return name === undefined
        ? [...sync, "--exit-code"]
        : [...sync, "-f", name];
    }

    case "migra": {
      return name === undefined ? ["db", "diff"] : ["db", "diff", "-f", name];
    }

    default: {
      const unreachable: never = workflow;

      return unreachable;
    }
  }
}

/** Advances a 14-digit UTC migration version by `step` seconds. */
function nextMigrationVersion(base: string, step: number): string {
  if (step === 0) {
    return base;
  }

  const parsed = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$/u.exec(base);

  if (parsed === null) {
    return String(BigInt(base) + BigInt(step)).padStart(base.length, "0");
  }

  const [, year, month, day, hour, minute, second] = parsed;

  const epoch = Date.UTC(
    Number(year),
    Number(month) - 1,
    Number(day),
    Number(hour),
    Number(minute),
    Number(second) + step,
  );

  return migrationVersion(new Date(epoch));
}

/**
 * Reserves strictly ordered, collision-free migration file paths for all
 * rendered segments and refuses to overwrite any existing file.
 */
export function reserveMigrationPaths(
  root: string,
  supabaseDir: string,
  name: string,
  files: readonly RenderedPlanFile[],
  existingMigrations: readonly string[],
  now: Date = new Date(),
): readonly { readonly path: string; readonly contents: string }[] {
  let maxExisting = "";

  for (const existing of existingMigrations) {
    const version = /^(\d+)_/u.exec(basename(existing))?.[1];

    if (version !== undefined && version > maxExisting) {
      maxExisting = version;
    }
  }

  let cursor = migrationVersion(now);

  if (maxExisting !== "" && cursor <= maxExisting) {
    cursor = nextMigrationVersion(maxExisting, 1);
  }

  const reserved: { path: string; contents: string }[] = [];

  for (let index = 0; index < files.length; index += 1) {
    const file = files[index];

    if (file === undefined) {
      continue;
    }

    const version = index === 0 ? cursor : nextMigrationVersion(cursor, index);
    const suffix = file.suffix ?? "";

    const filePath = join(
      root,
      supabaseDir,
      "migrations",
      `${version}_${name}${suffix}.sql`,
    );

    if (existsSync(filePath)) {
      throw new CliError(
        "check_failed",
        `Refusing to overwrite existing migration ${display(root, filePath)}.`,
      );
    }

    reserved.push({
      path: filePath,
      contents: formatMigrationFile(file.contents),
    });
  }

  return reserved;
}

/**
 * Publishes all reserved migration segments atomically with exclusive creation
 * (`link`) and removes every segment created by this call if a later segment
 * collides or fails, leaving prior files and concurrent writers intact.
 */
async function publishMigrationFiles(
  root: string,
  planned: readonly { readonly path: string; readonly contents: string }[],
  beforeWrite?: (path: string) => Promise<void>,
): Promise<void> {
  const temporary = planned.map(
    (entry, index) => `${entry.path}.${process.pid}.${String(index)}.tmp`,
  );

  const created: string[] = [];

  try {
    for (const [index, entry] of planned.entries()) {
      await mkdir(dirname(entry.path), { recursive: true });
      await writeFile(temporary[index] ?? entry.path, entry.contents);
    }

    for (const [index, entry] of planned.entries()) {
      const from = temporary[index] ?? entry.path;

      await beforeWrite?.(entry.path);

      try {
        await link(from, entry.path);
      } catch (error) {
        if (
          error instanceof Error &&
          "code" in error &&
          error.code === "EEXIST"
        ) {
          throw new CliError(
            "check_failed",
            `Refusing to overwrite existing migration ${display(root, entry.path)}.`,
          );
        }

        throw error;
      }

      created.push(entry.path);
      await rm(from, { force: true });
    }
  } catch (error) {
    for (const path of temporary) {
      try {
        await rm(path, { force: true });
      } catch {
        // Best-effort cleanup of sibling temp files.
      }
    }

    for (const path of created.toReversed()) {
      try {
        await rm(path, { force: true });
      } catch {
        // Best-effort rollback of created migration segments.
      }
    }

    throw error;
  }
}

/** Proof and safety flags that require the local in-stack planner. */
function unsupportedFallbackFlags(args: DbDiffFlags): readonly string[] {
  const flags: string[] = [];

  if (args.prove === true) {
    flags.push("--prove");
  }

  if (args["allow-unproven"] === true) {
    flags.push("--allow-unproven");
  }

  if (args["allow-data-loss"] === true) {
    flags.push("--allow-data-loss");
  }

  if (args["allow-platform-statements"] === true) {
    flags.push("--allow-platform-statements");
  }

  return flags;
}

/**
 * Turns the declarative schema into a migration with the Supabase CLI's command
 * for the project's workflow. When the CLI can't start its shadow database (no
 * shared memory segment left), or with `--in-stack`, it diffs inside the
 * running stack instead.
 */
export async function runDbDiff(
  config: ResolvedConfig,
  args: DbDiffFlags,
  env: CliEnv,
  deps: DbDiffDeps = DEFAULT_DIFF_DEPS,
): Promise<CommandResult> {
  const name = args.file;

  if (name !== undefined && !/^[\w-]+$/u.test(name)) {
    throw new CliError(
      "invalid_value",
      `--file "${name}" must be letters, digits, dashes or underscores.`,
      { flag: "--file" },
    );
  }

  const toml = await readSupabaseConfig(config.root);
  const workflow = sqlWorkflow(config, toml);

  if (workflow === "migrations") {
    throw new CliError(
      "usage",
      "db diff turns declarative schema files into a migration, and this project writes migrations directly (database.sql.workflow = migrations).",
    );
  }

  if (args["in-stack"] === true) {
    requirePgDelta("db diff --in-stack (the in-stack proof)", workflow);
  }

  let fellBack = false;
  const strictCoverage = !negatedFlag(args, "strict-coverage");
  const stack = args.stack ?? env.BETTER_SUPABASE_STACK;

  // A local pg-delta project plans with the library, which gates renames and data loss.
  const url: string | null = await databaseUrl(config, env, "", stack).catch(
    (cause: unknown) => {
      if (args["in-stack"] === true) {
        throw cause;
      }

      return null;
    },
  );

  const library =
    args["in-stack"] === true ||
    (workflow === "pg-delta" && url !== null && isLocalDatabaseUrl(url));

  if (!library) {
    const unsupported = unsupportedFallbackFlags(args);

    if (unsupported.length > 0) {
      throw new CliError(
        "usage",
        `db diff cannot enforce ${unsupported.join(", ")} through the Supabase CLI fallback. Start a local stack or pass --in-stack.`,
      );
    }

    const command = cliDiffCommand(workflow, name, strictCoverage);
    const exitCode = command.includes("--exit-code");
    const result = await deps.supabase(command, config.root, env);

    // `--exit-code` exits 2 when it printed a diff.
    if (result.code === 0 || (result.code === 2 && exitCode)) {
      return {
        code: 0,
        output: result.stdout.trim() || "No schema changes.",
        data: { engine: "supabase", command: ["supabase", ...command] },
      };
    }

    const output = `${result.stderr}\n${result.stdout}`;

    if (!isShadowFailure(output)) {
      // A CLI below the floor fails on the unknown flag, so name the version.
      if (exitCode) {
        const { stdout } = await deps.supabase(["--version"], config.root, env);

        assertCliVersion(parseCliVersion(stdout), "db diff");
      }

      return {
        code: 1,
        errorCode: "supabase_cli_failed",
        error: `supabase ${command.join(" ")} failed: ${output.trim()}`,
        data: { engine: "supabase", command: ["supabase", ...command] },
      };
    }

    fellBack = true;
    deps.log(
      "The Supabase CLI could not start its shadow database (no shared memory segment left), so db diff diffs inside the running stack. better-supabase dev stack prune frees segments.",
    );
  }

  if (url === null || !isLocalDatabaseUrl(url)) {
    throw new CliError(
      "usage",
      `db diff --in-stack works on a local stack, and the database is ${url === null ? "unknown" : databaseHost(url)}.`,
    );
  }

  const dir = toml?.dir ?? "supabase";

  const migrations = await migrationFiles(config.root, dir);

  // `run()` turns `--no-cache` off for the whole run, so no plan is stored.
  const planCache = openPlanCache(config.root);

  const result = await deps.inStackDiff({
    url,
    root: config.root,
    env,
    files: (await schemaPaths(config.root, toml, workflow)).files,
    schemasDir: declarativeSchemasDir(toml, workflow),
    migrations,
    allowDataLoss: args["allow-data-loss"] === true,
    allowPlatformStatements: args["allow-platform-statements"] === true,
    ...(config.sql.assumed === undefined
      ? {}
      : { assumed: config.sql.assumed }),
    strictCoverage,
    prove: args.prove === true,
    hints: await renameHints(config.root, migrations),
    log: deps.log,
    ...(planCache === undefined ? {} : { planCache }),
  });

  if (result.cache === "hit") {
    deps.log(
      "The schema files and the stack are unchanged since the last plan, so db diff used it again (--no-cache plans anew).",
    );
  }

  const { sql, warnings, skipped, schemaDml, segmentProblems } = result;

  const renderedFiles =
    result.files.length > 0
      ? result.files
      : sql === ""
        ? []
        : [
            {
              suffix: null,
              contents: sql,
              transactional: true,
              actionCount: 1,
            },
          ];

  for (const issue of result.issues) {
    if (issue.severity !== "error") {
      deps.log(issue.message);
    }
  }

  for (const warning of warnings) {
    const state =
      warning.routineState === undefined ? "" : ` (${warning.routineState})`;

    const loc =
      warning.file === undefined
        ? ""
        : `${warning.file}${warning.line === undefined ? "" : `:${String(warning.line)}`}: `;

    deps.log(`[${warning.code}${state}] ${loc}${warning.message}`);
  }

  for (const item of skipped) {
    deps.log(
      `Skipped statement in ${item.file}: ${item.stmt.split("\n")[0] ?? ""}`,
    );
  }

  const data = {
    engine: "in-stack",
    fellBack,
    cache: result.cache,
    changes: sql !== "",
    issues: result.issues,
    warnings,
    diagnostics: result.diagnostics,
    skipped,
    schemaDml,
    segmentProblems,
    blocking: result.blocking,
    custom: result.custom,
    platform: result.platform,
    ...(result.proof === undefined ? {} : { proof: result.proof }),
  };

  if (schemaDml.length > 0) {
    return {
      code: 1,
      errorCode: "check_failed",
      error: `Declarative schema files contain DML statements, so nothing was written:\n${schemaDml
        .map((item) => `  ${item.file}: ${item.stmt.split("\n")[0] ?? ""}`)
        .join(
          "\n",
        )}\nMove data statements to a migration or block data file, not declarative schemas or _custom/.`,
      data,
    };
  }

  if (segmentProblems.length > 0) {
    return {
      code: 1,
      errorCode: "check_failed",
      error: `The rendered migration cannot be executed cleanly by the Supabase runner, so nothing was written:\n${segmentProblems
        .map((problem) => `  ${problem}`)
        .join("\n")}`,
      data,
    };
  }

  if (result.blocking.length > 0) {
    return {
      code: 1,
      errorCode: "check_failed",
      error: `pg-delta cannot manage everything the schema files create, so nothing was written:\n${result.blocking
        .map((item) => `  [${item.code}] ${item.message}`)
        .join(
          "\n",
        )}\nDeliver those objects in a migration or \`_custom/\` file, or run again with --no-strict-coverage to leave them out.`,
      data,
    };
  }

  if (result.platformBlocked) {
    return {
      code: 1,
      errorCode: "check_failed",
      error: platformRefusal(result),
      data,
    };
  }

  if (result.proof?.status === "skipped" && args["allow-unproven"] !== true) {
    return {
      code: 1,
      errorCode: "check_failed",
      error: `The plan was not proved, so nothing was written: ${result.proof.reason}.\nNo supported way copies a running Supabase stack for the proof yet. Run again with --allow-unproven to write the plan without one.`,
      data,
    };
  }

  if (result.proof?.status === "failed") {
    return {
      code: 1,
      errorCode: "check_failed",
      error: `The plan did not hold up on a clone of the stack, so nothing was written:\n${result.proof.problems
        .map((problem) => `  ${problem}`)
        .join("\n")}`,
      data,
    };
  }

  for (const file of result.custom) {
    deps.log(
      file.status === "undelivered"
        ? `${file.path} has no \`-- pgdelta-migration:\` line, so nothing says which migration delivers it to your database. Add the line, or \`-- pgdelta-migration: none\`.`
        : `${file.path} names ${file.migration}, which does not exist.`,
    );
  }

  if (result.proof?.status === "skipped") {
    deps.log(`The plan was not proved: ${result.proof.reason}.`);
  }

  if (result.gate.blocked) {
    const ambiguous = result.gate.ambiguousHints;

    if (ambiguous.length > 0 && result.gate.destructive.length === 0) {
      return {
        code: 1,
        errorCode: "check_failed",
        error: `Ambiguous rename hint(s), so nothing was written:\n${ambiguous
          .map((hint) => `  ${hint.from} -> ${hint.to}`)
          .join("\n")}\nQualify each rename hint with schema and table.`,
        data,
      };
    }

    return {
      code: 1,
      errorCode: "check_failed",
      error: `The diff destroys data, so nothing was written:\n${result.gate.destructive
        .map((action) => `  ${action.sql.split("\n")[0] ?? ""}`)
        .join(
          "\n",
        )}\nRename with \`-- bsb: rename old -> new\` in a migration, or run again with --allow-data-loss.`,
      data,
    };
  }

  if (sql === "") {
    return { code: 0, output: "No schema changes.", data };
  }

  if (name === undefined) {
    return { code: 0, output: sql, data };
  }

  const planned = reserveMigrationPaths(
    config.root,
    dir,
    name,
    renderedFiles,
    migrations,
  );

  await publishMigrationFiles(config.root, planned, deps.beforeWriteMigration);

  const written = planned.map((entry) => display(config.root, entry.path));

  return {
    code: 0,
    output:
      written.length === 1
        ? `Wrote ${written[0] ?? ""}. Review it before you apply it.`
        : `Wrote ${String(written.length)} migration files:\n${written.map((item) => `  ${item}`).join("\n")}\nReview them before you apply them.`,
    data: { ...data, file: written[0], files: written },
  };
}

/** Why the plan was refused, what it holds, and what to use instead. */
function platformRefusal(result: InStackDiffResult): string {
  const warnings = result.diagnostics.flatMap((diagnostic) =>
    diagnostic.code === "unmanaged_member_acl"
      ? [`pg-delta: ${diagnostic.message}`]
      : [],
  );

  return [
    "The plan holds statements the in-stack shadow invents, so nothing was written:",
    ...platformSummary(result.platform),
    BASELINE_REASON,
    ...[...new Set(warnings)].slice(0, 1),
    BASELINE_ADVICE,
    "Run again with --allow-platform-statements only if you mean to change default privileges or drop an extension.",
  ].join("\n");
}

export const dbDiffCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db diff"),
  args: { ...DIFF_ARGS, ...STACK_ARG },
  run: (args, { config, env, log }) =>
    log.progress("Diffing the schema files", () =>
      runDbDiff(config, args, env, { ...DEFAULT_DIFF_DEPS, log: log.info }),
    ),
});
