import type { AnyCommand, CliOptions } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type {
  ResetResult,
  TemplateContext,
  TemplateEntry,
} from "../db-reset.ts";
import type { CliEnv } from "../env.ts";

import { baselineContext } from "../baseline/stack.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { commandMeta } from "../core/manifest.ts";
import { negatedFlag } from "../core/negated.ts";
import {
  DEFAULT_KEEP,
  dropTemplates,
  listTemplates,
  resetDatabase,
  saveTemplate,
  templateContext,
} from "../db-reset.ts";

const SEED_ARGS = {
  "no-seed": {
    type: "boolean",
    description:
      "Leave out the seed files and bucket objects, as supabase db reset --no-seed does",
  },
  "sql-paths": {
    type: "string",
    description:
      "Seed files instead of [db.seed] sql_paths, relative to the supabase folder; repeat or separate with commas",
    valueHint: "glob",
  },
} as const;

const KEEP_ARG = {
  keep: {
    type: "string",
    description: "Templates to keep in the stack, the newest first (default 2)",
    valueHint: "n",
  },
} as const;

const RESET_ARGS = {
  "no-seed": {
    type: "boolean",
    description:
      "Leave out the seed files and bucket objects, as supabase db reset --no-seed does",
  },
  "sql-paths": {
    type: "string",
    description:
      "Seed files instead of [db.seed] sql_paths, relative to the supabase folder; repeat or separate with commas",
    valueHint: "glob",
  },
  keep: {
    type: "string",
    description: "Templates to keep in the stack, the newest first (default 2)",
    valueHint: "n",
  },
  full: {
    type: "boolean",
    description:
      "Run supabase db reset even when a template matches, and save a new one",
  },
} as const;

type SeedFlags = CliOptions<typeof SEED_ARGS & typeof KEEP_ARG>;

function sqlPaths(args: SeedFlags): readonly string[] {
  const value: unknown = args["sql-paths"];
  const values = Array.isArray(value) ? value : [value];

  return values
    .flatMap((each) => (typeof each === "string" ? each.split(",") : []))
    .map((each) => each.trim())
    .filter((each) => each !== "");
}

function keepOf(args: SeedFlags): number {
  if (args.keep === undefined) {
    return DEFAULT_KEEP;
  }

  const keep = Number(args.keep);

  if (!Number.isInteger(keep) || keep < 1) {
    throw new CliError("invalid_value", "--keep takes a whole number from 1.", {
      flag: "--keep",
    });
  }

  return keep;
}

const seconds = (ms: number): string => `${(ms / 1000).toFixed(2)} s`;

function timingLines(timings: Readonly<Record<string, number>>): string[] {
  return Object.entries(timings).map(
    ([step, ms]) => `  ${step}: ${seconds(ms)}`,
  );
}

function resetOutput(result: ResetResult): string {
  const total = Object.values(result.timings).reduce((a, b) => a + b, 0);

  return [
    result.mode === "template"
      ? `Swapped postgres for ${result.template} in ${seconds(total)}.`
      : `Ran supabase db reset (${result.reason ?? "no template"}) and saved ${result.template}.`,
    ...(result.services.length === 0
      ? []
      : [`Reconnected: ${result.services.join(", ")}.`]),
    ...(result.late.length === 0
      ? []
      : [
          `Still not answering after 15 s: ${result.late.join(", ")}. Check supabase status.`,
        ]),
    ...(result.restoredObjects === 0
      ? []
      : [
          `Ran supabase seed buckets for ${String(result.restoredObjects)} bucket seed file(s) whose files were gone.`,
        ]),
    ...(result.orphanObjects === 0
      ? []
      : [
          `${String(result.orphanObjects)} Storage object(s) came back without a file; run supabase db reset to restore them.`,
        ]),
    ...timingLines(result.timings),
  ].join("\n");
}

type Context = Parameters<typeof baselineContext>;

function context(...args: Context): TemplateContext {
  return templateContext(baselineContext(...args));
}

/** `db reset`: a template swap when one matches, else a full reset. */
export async function runDbReset(
  args: CliOptions<typeof RESET_ARGS>,
  ctx: TemplateContext,
): Promise<CommandResult> {
  const result = await resetDatabase(ctx, {
    seed: !negatedFlag(args, "seed"),
    sqlPaths: sqlPaths(args),
    full: args.full === true,
    keep: keepOf(args),
  });

  return { code: 0, output: resetOutput(result), data: { ...result } };
}

/** `db template save`: the main database as it is now becomes the template. */
export async function runTemplateSave(
  args: SeedFlags,
  ctx: TemplateContext,
): Promise<CommandResult> {
  const result = await saveTemplate(ctx, {
    seed: !negatedFlag(args, "seed"),
    sqlPaths: sqlPaths(args),
    keep: keepOf(args),
  });

  return {
    code: 0,
    output: [
      `Saved ${result.template} in ${seconds(result.ms)}.`,
      ...(result.dropped.length === 0
        ? []
        : [`Dropped ${result.dropped.join(", ")}.`]),
    ].join("\n"),
    data: { ...result },
  };
}

const megabytes = (bytes: number): string =>
  `${(bytes / (1024 * 1024)).toFixed(0)} MB`;

function templateLine(template: TemplateEntry): string {
  return `${template.name}  ${megabytes(template.bytes)}  ${template.createdAt ?? "unknown date"}`;
}

/** `db template ls`. */
export async function runTemplateLs(
  ctx: TemplateContext,
): Promise<CommandResult> {
  const found = await listTemplates(ctx);

  return {
    code: 0,
    output:
      found.length === 0
        ? "No templates in this stack."
        : found.map(templateLine).join("\n"),
    data: { templates: found },
  };
}

/** `db template drop`. */
export async function runTemplateDrop(
  ctx: TemplateContext,
): Promise<CommandResult> {
  const result = await dropTemplates(ctx);

  return {
    code: 0,
    output:
      result.dropped.length === 0
        ? "No templates to drop."
        : `Dropped ${result.dropped.join(", ")}.`,
    data: { ...result },
  };
}

function logged(
  root: string,
  env: CliEnv,
  info: (line: string) => void,
): TemplateContext {
  return context(root, env, info);
}

export const dbResetCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db reset"),
  args: RESET_ARGS,
  lists: ["sql-paths"],
  run: (args, { config, env, log, requireConsent }) => {
    requireConsent({
      effect: "database-reset",
      detail: "db reset replaces the local postgres database",
    });

    return runDbReset(
      args,
      logged(config.root, env, (line) => {
        log.info(line);
      }),
    );
  },
});

export const dbTemplateSaveCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db template save"),
  args: { ...SEED_ARGS, ...KEEP_ARG },
  lists: ["sql-paths"],
  run: (args, { config, env, log }) =>
    runTemplateSave(
      args,
      logged(config.root, env, (line) => {
        log.info(line);
      }),
    ),
});

export const dbTemplateLsCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db template ls"),
  args: {},
  run: (_args, { config, env, log }) =>
    runTemplateLs(
      logged(config.root, env, (line) => {
        log.info(line);
      }),
    ),
});

export const dbTemplateDropCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db template drop"),
  args: {},
  run: (_args, { config, env, log }) =>
    runTemplateDrop(
      logged(config.root, env, (line) => {
        log.info(line);
      }),
    ),
});
