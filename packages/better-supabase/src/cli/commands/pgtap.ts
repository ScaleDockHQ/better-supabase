import { join } from "node:path";

import type { AnyCommand, CliOptions } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type { TemplateContext } from "../db-reset.ts";
import type { CloneSource, PgtapResult } from "../pgtap/runner.ts";

import { baselineContext } from "../baseline/stack.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { commandMeta } from "../core/manifest.ts";
import { templateContext } from "../db-reset.ts";
import { runPgtap, STREAM_IDLE_LIMIT_MS } from "../pgtap/runner.ts";

const ARGS = {
  path: {
    type: "positional",
    required: false,
    variadic: true,
    description: "Test files or folders (default supabase/tests)",
  },
  shards: {
    type: "string",
    description:
      "Databases to run files in at once; 1 runs in postgres itself (default half the cores, at most 4)",
    valueHint: "n",
  },
  setup: {
    type: "string",
    description:
      "Files that run first, once, and whose changes every shard inherits (default the files named 000_*)",
    valueHint: "file",
  },
  from: {
    type: "string",
    description:
      "What the shards copy: the matching template, else postgres (auto), or only one of them",
    valueHint: "auto|template|postgres",
  },
} as const;

type Flags = CliOptions<typeof ARGS> & { readonly _?: readonly string[] };

const SOURCES: readonly CloneSource[] = ["auto", "template", "postgres"];

function shardsOf(value: string | undefined): number | undefined {
  if (value === undefined) {
    return undefined;
  }

  const shards = Number(value);

  if (!Number.isInteger(shards) || shards < 1) {
    throw new CliError(
      "invalid_value",
      "--shards takes a whole number from 1.",
      { flag: "--shards" },
    );
  }

  return shards;
}

function fromOf(value: string | undefined): CloneSource {
  const found = SOURCES.find((source) => source === (value ?? "auto"));

  if (found === undefined) {
    throw new CliError(
      "invalid_value",
      `--from takes ${SOURCES.join(", ")}, not ${String(value)}.`,
      { flag: "--from" },
    );
  }

  return found;
}

function listOf(value: unknown): readonly string[] | undefined {
  const values = Array.isArray(value) ? value : [value];

  const list = values
    .flatMap((each) => (typeof each === "string" ? each.split(",") : []))
    .map((each) => each.trim())
    .filter((each) => each !== "");

  return list.length === 0 ? undefined : list;
}

const seconds = (ms: number | undefined): string =>
  `${((ms ?? 0) / 1000).toFixed(1)} s`;

function summary(result: PgtapResult): string {
  const failed = result.files.filter((file) => !file.ok);

  return [
    ...failed.map((file) => `FAIL ${file.file}: ${file.problem ?? "failed"}`),
    ...(failed.length === 0 ? [] : [""]),
    `${String(result.files.length - failed.length)} of ${String(result.files.length)} file(s) passed, ${String(result.tests)} test(s), ${String(result.shards)} shard(s) from ${result.source}, in ${seconds(result.timings["total"])}.`,
    ...result.slow.map(
      (file) =>
        `Warning: ${file} ran longer than ${String(STREAM_IDLE_LIMIT_MS / 60_000)} minutes; before Supabase CLI 3.6.0, supabase test db drops a file that prints nothing for about six minutes. Update the CLI or split the file.`,
    ),
  ].join("\n");
}

/** `db test`: pgTAP files on template clones, several at once. */
export async function runDbTest(
  args: Flags,
  ctx: TemplateContext,
  signal?: AbortSignal,
): Promise<CommandResult> {
  const paths = args._ ?? [];
  const setup = listOf(args.setup);
  const shards = shardsOf(args.shards);

  const result = await runPgtap(ctx, {
    ...(paths.length === 0 ? {} : { paths }),
    ...(setup === undefined ? {} : { setup }),
    from: fromOf(args.from),
    timingsFile: join(
      ctx.root,
      "node_modules",
      ".cache",
      "better-supabase",
      "pgtap-timings.json",
    ),
    ...(shards === undefined ? {} : { shards }),
    ...(signal === undefined ? {} : { signal }),
  });

  return {
    code: result.failed === 0 ? 0 : 1,
    ...(result.failed === 0 ? {} : { errorCode: "check_failed" }),
    output: summary(result),
    data: { ...result },
  };
}

export const dbTestCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db test"),
  args: ARGS,
  lists: ["setup"],
  run: (args, { config, env, log, signal }) =>
    runDbTest(
      args,
      templateContext(
        baselineContext(config.root, env, (line) => {
          log.info(line);
        }),
      ),
      signal,
    ),
});
