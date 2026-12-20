import { existsSync } from "node:fs";
import { resolve } from "node:path";

import type { GenTask, ResolvedConfig } from "../../config/index.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Paint } from "../style.ts";

import { failedResult, parseNames } from "../core/errors.ts";
import { withStagedFiles } from "../core/files.ts";
import { GEN_TASKS, isGenTask } from "../names.ts";
import { runEnv } from "./env.ts";
import { runPowerSync } from "./powersync.ts";
import { runSeed } from "./seed.ts";
import { runSpec, specOptionsFromConfig } from "./spec.ts";
import { runSql } from "./sql.ts";

/** One task's result in a `gen` run. */
export interface TaskResult {
  readonly task: GenTask;
  readonly result: CommandResult;
}

export interface StepOptions {
  readonly config: ResolvedConfig;
  readonly env: CliEnv;
  readonly check: boolean;
  readonly dryRun?: boolean;
  readonly force?: boolean;
  readonly paint: Paint;
  /**
   * Staged files produced by earlier tasks in this run (absolute paths to
   * contents), exposed to downstream imports/readers in every mode.
   */
  readonly staged?: Map<string, string>;
}

/** Tasks run in this order whatever order the config lists them in. */
const ORDER: ReadonlyMap<GenTask, number> = new Map(
  GEN_TASKS.map((task, index) => [task, index]),
);

/** Checks `--only` names. Returns an error message for an unknown one. */
export function parseTasks(
  names: readonly string[],
): readonly GenTask[] | string {
  return parseNames(names, isGenTask, "gen task", GEN_TASKS);
}

/**
 * The tasks `gen` runs, in pipeline order: `--only`, then `gen.tasks`, then
 * every task the config sets up.
 */
export function selectTasks(
  config: ResolvedConfig,
  requested: readonly GenTask[] | undefined,
): readonly GenTask[] {
  const named = requested ?? config.gen.tasks;

  if (named === undefined) {
    return configuredTasks(config);
  }

  return [...new Set(named)].toSorted(
    (a, b) => (ORDER.get(a) ?? 0) - (ORDER.get(b) ?? 0),
  );
}

/** Every task the config sets up. `env` runs only when a task list names it. */
export function configuredTasks(config: ResolvedConfig): readonly GenTask[] {
  const exists = (path: string): boolean =>
    existsSync(resolve(config.root, path));

  const configured: Readonly<Record<GenTask, () => boolean>> = {
    types: () => true,
    sql: () =>
      config.blockNames.length > 0 || config.realtime.policies !== undefined,
    powersync: () => config.gen.powersync !== undefined,
    spec: () => exists(config.specs.entry),
    seed: () => exists(config.seed.entry),
    env: () => false,
  };

  return GEN_TASKS.filter((task) => configured[task]());
}

/**
 * Files the steps after `types` read, so `gen --watch` reruns them when one
 * changes.
 */
export function stepInputs(
  config: ResolvedConfig,
  tasks: readonly GenTask[],
): string[] {
  const at = (path: string): string => resolve(config.root, path);

  const inputs: Readonly<Record<GenTask, () => readonly string[]>> = {
    types: () => [],
    sql: () => [],
    powersync: () => [],
    spec: () => [
      at(config.specs.entry),
      ...config.specs.outputs.flatMap((output) =>
        (output.overlays ?? []).map(at),
      ),
    ],
    seed: () => [at(config.seed.entry)],
    env: () => [],
  };

  return tasks.flatMap((task) => inputs[task]());
}

const STEPS: Readonly<
  Record<
    Exclude<GenTask, "types">,
    (options: StepOptions) => Promise<CommandResult>
  >
> = {
  sql: ({ config, check, dryRun, force, paint, staged }) =>
    runSql(config, { _: ["sync"], check, "dry-run": dryRun, force }, paint, {
      now: () => new Date(),
      ...(staged === undefined ? {} : { staged }),
    }),
  powersync: ({ config, check, dryRun, force }) =>
    runPowerSync(config, { check, "dry-run": dryRun, force }),
  spec: ({ config, check, dryRun }) =>
    runSpec(
      specOptionsFromConfig(
        config,
        check ? "check" : "emit",
        dryRun === true ? { dryRun } : {},
      ),
    ),
  seed: ({ config, check, dryRun, force, env }) =>
    runSeed(config, { check, "dry-run": dryRun, force }, env),
  env: async ({ config, check, dryRun, env }) =>
    check
      ? {
          code: 0,
          output: "Skipped: env writes local keys, so --check leaves it out.",
        }
      : runEnv(config, { "dry-run": dryRun }, env),
};

/**
 * Runs the steps after `types`, in order. Non-env steps run with the staged
 * files from earlier steps exposed to imports and readers in every mode; `env`
 * stays separate because it writes local environment keys. A write run stops at
 * the first failure, since later steps read what earlier ones wrote; `--check`
 * runs every step so it reports everything that is out of date.
 */
export async function runSteps(
  tasks: readonly GenTask[],
  options: StepOptions,
  previous: readonly TaskResult[] = [],
): Promise<TaskResult[]> {
  const results = [...previous];
  const staged = options.staged;

  for (const task of tasks) {
    if (task === "types") {
      continue;
    }

    if (!options.check && results.some(({ result }) => result.code !== 0)) {
      break;
    }

    const execute = (): Promise<CommandResult> => STEPS[task](options);

    const runStep =
      task === "env" || staged === undefined || staged.size === 0
        ? execute
        : (): Promise<CommandResult> => withStagedFiles(staged, execute);

    const result = await runStep().catch(failedResult);
    results.push({ task, result });
  }

  return results;
}

const indent = (text: string): string =>
  text
    .split("\n")
    .map((line) => (line === "" ? line : `  ${line}`))
    .join("\n");

/**
 * One result for the run. A single task returns its own result unchanged;
 * several tasks get a section each, the first failing exit code and every
 * error.
 */
export function combineResults(results: readonly TaskResult[]): CommandResult {
  const [only] = results;

  if (results.length === 1 && only) {
    return only.result;
  }

  const output = results
    .flatMap(({ task, result }) =>
      result.output
        ? [`[${task}]\n${indent(result.output)}`]
        : [`[${task}] done`],
    )
    .join("\n");

  const errors = results.flatMap(({ task, result }) =>
    result.error ? [`[${task}] ${result.error}`] : [],
  );

  const failed = results.find(({ result }) => result.code !== 0);

  return {
    code: failed?.result.code ?? 0,
    output,
    ...(errors.length > 0 ? { error: errors.join("\n") } : {}),
    data: {
      tasks: Object.fromEntries(
        results.map(({ task, result }) => [
          task,
          {
            code: result.code,
            ...(result.data === undefined ? {} : { data: result.data }),
          },
        ]),
      ),
    },
  };
}
