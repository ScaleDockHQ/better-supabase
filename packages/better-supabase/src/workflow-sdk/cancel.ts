import type { World } from "@workflow/world";

import { getRun } from "workflow/api";
import { EntityConflictError, WorkflowRunNotFoundError } from "workflow/errors";
import { getWorld } from "workflow/runtime";

import type { Logger } from "../core/logger.ts";
import type { AsyncResult } from "../core/result.ts";
import type { WorkflowRunMirror } from "./mirror.ts";

import { run } from "../blocks/shared.ts";
import { consoleLogger } from "../core/logger.ts";
import { nowInstant } from "../core/temporal.ts";
import { WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { WORKFLOW_SDK_ENGINE } from "./engine.ts";
import { mirrorRun } from "./mirror.ts";

/** A run status that can still be cancelled. */
const OPEN_STATUSES = ["pending", "running"] as const;

export interface CancelRunsOptions {
  /** The World to cancel in. Defaults to the configured one. */
  readonly world?: World;
  /** Recorded on each `run_cancelled` event (at most 512 characters). */
  readonly reason?: string;
  /** Runs per `cancelMany` call, at most 100. Defaults to 100. */
  readonly batch?: number;
  /** Runs cancelled at a time on a World without `cancelMany`. Defaults to 10. */
  readonly concurrency?: number;
  /**
   * Records each cancelled run as `cancelled` in the `workflows` module's runs,
   * for a World that does not copy its runs there (see `WorkflowRunMirror`).
   * The lifecycle hooks report only `completed` and `failed`, so without it a
   * cancelled run keeps its last status. The write is best effort: a failure is
   * logged and the result stays the same.
   */
  readonly mirror?: WorkflowRunMirror;
  /** Where a failed mirror write is logged. Defaults to the console. */
  readonly logger?: Logger;
}

export interface CancelTenantRunsOptions extends CancelRunsOptions {
  /** Only runs of this workflow. */
  readonly workflowName?: string;
  /** Stops after this many runs. Defaults to 10000. */
  readonly limit?: number;
}

/** A run whose cancel failed. */
export interface FailedRunCancel {
  readonly runId: string;
  /**
   * What the World threw, or an error with the `code` and `retryable` that
   * `cancelMany` reported.
   */
  readonly error: unknown;
}

export interface CancelRunsResult {
  /** Runs this call cancelled. */
  readonly cancelled: readonly string[];
  /** Runs that were already cancelled, had finished or do not exist. */
  readonly settled: readonly string[];
  /** Runs whose cancel failed, for the caller to retry. */
  readonly failed: readonly FailedRunCancel[];
}

/** A run to cancel, with its workflow when the caller knows it. */
interface CancelTarget {
  readonly runId: string;
  readonly workflowName?: string;
}

interface Tally {
  readonly cancelled: string[];
  readonly settled: string[];
  readonly failed: FailedRunCancel[];
  /** Runs the mirror records: cancelled by this call, or before it. */
  readonly ended: string[];
}

async function cancelWithWorld(
  cancelMany: NonNullable<World["runs"]["cancelMany"]>,
  ids: readonly string[],
  reason: string | undefined,
  tally: Tally,
): Promise<void> {
  const report = await cancelMany({
    runIds: [...ids],
    ...(reason === undefined ? {} : { cancelReason: reason }),
  });

  for (const result of report.results) {
    switch (result.outcome) {
      case "cancelled": {
        tally.cancelled.push(result.runId);
        tally.ended.push(result.runId);
        break;
      }

      case "already_cancelled": {
        tally.settled.push(result.runId);
        tally.ended.push(result.runId);
        break;
      }

      case "not_cancellable":
      case "not_found": {
        tally.settled.push(result.runId);
        break;
      }

      case "failed": {
        tally.failed.push({
          runId: result.runId,
          error: Object.assign(
            new Error(`The World did not cancel the run (${result.code})`),
            { code: result.code, retryable: result.retryable },
          ),
        });
        break;
      }

      default: {
        const unknown: never = result;

        throw new TypeError(
          `Unknown cancel outcome ${JSON.stringify(unknown)}`,
        );
      }
    }
  }
}

async function cancelOneByOne(
  ids: readonly string[],
  reason: string | undefined,
  tally: Tally,
): Promise<void> {
  const done = await Promise.allSettled(
    ids.map((id) =>
      getRun(id).cancel(reason === undefined ? {} : { cancelReason: reason }),
    ),
  );

  for (const [index, outcome] of done.entries()) {
    const runId = ids[index] ?? "";

    if (outcome.status === "fulfilled") {
      // The World accepts a cancel of a cancelled run and refuses one of a run
      // that ended another way, so a fulfilled cancel leaves the run cancelled.
      tally.cancelled.push(runId);
      tally.ended.push(runId);
    } else if (
      EntityConflictError.is(outcome.reason) ||
      WorkflowRunNotFoundError.is(outcome.reason)
    ) {
      tally.settled.push(runId);
    } else {
      tally.failed.push({ runId, error: outcome.reason });
    }
  }
}

const positive = (value: number | undefined, fallback: number): number =>
  Math.max(1, Math.trunc(value ?? fallback));

/**
 * The one cancel both `cancelRuns` and `cancelTenantRuns` run: `cancelMany`
 * where the World has it, one run at a time otherwise, then the mirror.
 */
async function cancelTargets(
  world: World,
  targets: readonly CancelTarget[],
  options: CancelRunsOptions,
): Promise<CancelRunsResult> {
  const tally: Tally = { cancelled: [], settled: [], failed: [], ended: [] };
  const ids = targets.map((target) => target.runId);
  const cancelMany = world.runs.cancelMany?.bind(world.runs);

  const size =
    cancelMany === undefined
      ? positive(options.concurrency, 10)
      : Math.min(positive(options.batch, 100), 100);

  for (let at = 0; at < ids.length; at += size) {
    const slice = ids.slice(at, at + size);

    await (cancelMany === undefined
      ? cancelOneByOne(slice, options.reason, tally)
      : cancelWithWorld(cancelMany, slice, options.reason, tally));
  }

  const { mirror } = options;

  if (mirror !== undefined) {
    const logger = options.logger ?? consoleLogger;

    const names = new Map(
      targets.map((target) => [target.runId, target.workflowName]),
    );

    for (const runId of tally.ended) {
      try {
        await mirrorRun(
          mirror,
          {
            engine: WORKFLOW_SDK_ENGINE,
            externalId: runId,
            definition: names.get(runId) ?? (await getRun(runId).workflowName),
            status: "cancelled",
            completedAt: nowInstant(),
          },
          logger,
        );
      } catch (cause) {
        logger.error("workflow run mirror could not read the run", { cause });
      }
    }
  }

  return {
    cancelled: tally.cancelled,
    settled: tally.settled,
    failed: tally.failed,
  };
}

/**
 * Cancels each run: with `runs.cancelMany` where the World has it (Vercel), a
 * few at a time otherwise. A run that fails to cancel is listed in `failed` and
 * does not stop the others, and the call can be repeated, since cancelling is
 * idempotent. Pass `mirror` on a World that does not copy its runs to the
 * `workflows` module, so the cancelled runs read `cancelled` there.
 */
export function cancelRuns(
  runIds: readonly string[],
  options: CancelRunsOptions = {},
): AsyncResult<CancelRunsResult> {
  return run(async () =>
    cancelTargets(
      options.world ?? (await getWorld()),
      [...new Set(runIds)].map((runId) => ({ runId })),
      options,
    ),
  );
}

/**
 * Cancels every open run that carries the `bsb.tenant` attribute `tenant`, for
 * an offboarded or suspended tenant. It lists runs through the World's
 * `analytics`, then cancels them the way `cancelRuns` does. A run that ended
 * since the listing counts as settled. It never throws for a World error:
 * failed runs come back in `failed` and the call can be repeated. Needs a World
 * with `analytics`.
 */
export function cancelTenantRuns(
  tenant: string,
  options: CancelTenantRunsOptions = {},
): AsyncResult<CancelRunsResult> {
  return run(async () => {
    if (tenant === "") {
      throw new TypeError("better-supabase: cancelTenantRuns needs a tenant");
    }

    const world = options.world ?? (await getWorld());

    if (world.analytics === undefined) {
      throw new TypeError(
        "better-supabase: cancelTenantRuns needs a World with analytics to list the tenant's runs",
      );
    }

    const limit = options.limit ?? 10_000;
    const targets = new Map<string, CancelTarget>();

    for (const status of OPEN_STATUSES) {
      let cursor: string | undefined;

      while (targets.size < limit) {
        const page = await world.analytics.runs.list({
          status,
          attributes: { [WORKFLOW_ATTRIBUTES.tenant]: tenant },
          pagination: {
            limit: 1000,
            ...(cursor === undefined ? {} : { cursor }),
          },
          ...(options.workflowName === undefined
            ? {}
            : { workflowName: options.workflowName }),
        });

        for (const item of page.data) {
          targets.set(item.runId, {
            runId: item.runId,
            workflowName: item.workflowName,
          });
        }

        if (!page.hasMore || page.cursor === null) {
          break;
        }

        cursor = page.cursor;
      }
    }

    return cancelTargets(world, [...targets.values()].slice(0, limit), options);
  });
}
