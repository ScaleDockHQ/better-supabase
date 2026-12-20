import { existsSync } from "node:fs";
import { resolve } from "node:path";

import type { GenTask, ResolvedConfig } from "../../config/index.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Paint } from "../style.ts";
import type {
  ArtifactTask,
  StagedTaskOutcome,
  StagedTaskPlan,
} from "./gen-stage.ts";

import { failedResult, parseNames } from "../core/errors.ts";
import { withStagedFiles } from "../core/files.ts";
import { GEN_TASKS, isGenTask } from "../names.ts";
import { stageSqlSync } from "../sql/sync.ts";
import { runEnv } from "./env.ts";
import { commitStagedTasks } from "./gen-stage.ts";
import { stagePowerSync } from "./powersync.ts";
import { stageSeed } from "./seed.ts";
import { specOptionsFromConfig, stageSpec } from "./spec.ts";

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

const STAGE_STEPS: Readonly<
  Record<
    Exclude<ArtifactTask, "types">,
    (options: StepOptions) => Promise<StagedTaskOutcome>
  >
> = {
  sql: ({ config, check, dryRun, force, paint }) =>
    stageSqlSync(
      config,
      { _: ["sync"], check, "dry-run": dryRun, force },
      paint,
      () => new Date(),
    ),
  powersync: ({ config, check, dryRun, force }) =>
    stagePowerSync(config, { check, "dry-run": dryRun, force }),
  spec: ({ config, check, dryRun }) =>
    stageSpec(
      specOptionsFromConfig(
        config,
        check ? "check" : "emit",
        dryRun === true ? { dryRun } : {},
      ),
    ),
  seed: ({ config, check, dryRun, force, env }) =>
    stageSeed(config, { check, "dry-run": dryRun, force }, env),
};

function mergeStaged(
  target: Map<string, string>,
  config: ResolvedConfig,
  plan: StagedTaskPlan,
): void {
  if (plan.staged !== undefined) {
    for (const [path, contents] of plan.staged) {
      target.set(path, contents);
    }
  }

  for (const file of plan.files) {
    const abs = resolve(config.root, file.path);

    if (!target.has(abs)) {
      target.set(abs, file.contents);
    }
  }
}

/**
 * Stages every selected artifact task in pipeline order, exposing earlier
 * tasks' staged outputs to downstream imports and readers via
 * `withStagedFiles`, then preflights and commits all staged plans together with
 * the portable ownership manifest in a single `FilePlan`. `env` stays separate
 * because it writes local environment keys.
 */
export async function runStagedPipeline(
  tasks: readonly GenTask[],
  options: StepOptions,
  stageTypes?: () => Promise<StagedTaskOutcome>,
  previous: readonly TaskResult[] = [],
): Promise<TaskResult[]> {
  const staged = options.staged ?? new Map<string, string>();
  const doneByTask = new Map<GenTask, CommandResult>();
  const order: GenTask[] = [];
  const plans: StagedTaskPlan[] = [];

  for (const entry of previous) {
    doneByTask.set(entry.task, entry.result);
    order.push(entry.task);
  }

  let aborted =
    !options.check && previous.some(({ result }) => result.code !== 0);

  for (const task of tasks) {
    if (task === "env") {
      continue;
    }

    if (task === "types" && stageTypes === undefined) {
      continue;
    }

    if (aborted) {
      break;
    }

    order.push(task);

    const execute = (): Promise<StagedTaskOutcome> =>
      task === "types" ? stageTypes!() : STAGE_STEPS[task](options);

    let outcome: StagedTaskOutcome;

    try {
      outcome =
        staged.size === 0
          ? await execute()
          : await withStagedFiles(staged, execute);
    } catch (error) {
      outcome = { kind: "done", result: failedResult(error) };
    }

    if (outcome.kind === "done") {
      doneByTask.set(task, outcome.result);

      if (!options.check && outcome.result.code !== 0) {
        aborted = true;
      }

      continue;
    }

    plans.push(outcome.plan);
    mergeStaged(staged, options.config, outcome.plan);
  }

  if (aborted) {
    for (const plan of plans) {
      doneByTask.set(plan.task, {
        code: 0,
        output: "Skipped: not written because a later task failed.",
      });
    }
  } else if (plans.length > 0) {
    try {
      const committed = await commitStagedTasks(
        options.config,
        plans,
        {
          check: options.check,
          "dry-run": options.dryRun === true,
          force: options.force === true,
        },
        options.paint,
      );

      for (const entry of committed) {
        doneByTask.set(entry.task, entry.result);
      }
    } catch (error) {
      const failed = failedResult(error);
      const last = plans.at(-1)!;

      for (const plan of plans) {
        doneByTask.set(
          plan.task,
          plan.task === last.task
            ? failed
            : {
                code: 0,
                output:
                  "Skipped: not written because the combined commit failed.",
              },
        );
      }
    }
  }

  const results: TaskResult[] = order.flatMap((task) => {
    const result = doneByTask.get(task);

    return result === undefined ? [] : [{ task, result }];
  });

  if (tasks.includes("env")) {
    const hasFailure = results.some(({ result }) => result.code !== 0);

    if (options.check) {
      results.push({
        task: "env",
        result: {
          code: 0,
          output: "Skipped: env writes local keys, so --check leaves it out.",
        },
      });
    } else if (!hasFailure) {
      const envResult = await runEnv(
        options.config,
        { "dry-run": options.dryRun },
        options.env,
      ).catch(failedResult);

      results.push({ task: "env", result: envResult });
    }
  }

  return results;
}

/**
 * Runs the steps after `types`, in order. Non-env steps stage together and
 * commit atomically in one `FilePlan` with the ownership manifest; `env` stays
 * separate because it writes local environment keys.
 */
export async function runSteps(
  tasks: readonly GenTask[],
  options: StepOptions,
  previous: readonly TaskResult[] = [],
): Promise<TaskResult[]> {
  return runStagedPipeline(tasks, options, undefined, previous);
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
    ...(failed?.result.errorCode === undefined
      ? {}
      : { errorCode: failed.result.errorCode }),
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
