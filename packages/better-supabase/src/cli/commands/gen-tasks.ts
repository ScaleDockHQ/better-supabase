import type { GenTask } from "../../config/index.ts";
import type { CommandResult } from "../core/io.ts";
import type { GenOptions } from "../gen/run.ts";
import type { IntrospectionSource } from "../introspect/source.ts";
import type { Snapshot } from "../introspect/types.ts";

import { sqlOwnsReadSets, stageGen } from "../gen/run.ts";
import { catalogFingerprint } from "../introspect/fingerprint.ts";
import { plain } from "../style.ts";
import { combineResults, runStagedPipeline } from "./gen-pipeline.ts";
import { getSnapshot } from "./snapshot.ts";

/**
 * Reads the schema when it may have changed. Returns the new change marker (the
 * catalog fingerprint, or the snapshot itself when the source has none) and the
 * snapshot, or no snapshot when the fingerprint still matches `last`.
 */
export async function poll(
  options: GenOptions,
  db: IntrospectionSource | undefined,
  last: string,
): Promise<{ marker: string; snapshot?: Snapshot }> {
  const fingerprint = db
    ? await catalogFingerprint(db.queryable).catch(() => undefined)
    : undefined;

  if (fingerprint !== undefined && fingerprint === last) {
    return { marker: last };
  }

  const snapshot = await getSnapshot(
    options.config,
    options.env,
    options,
    undefined,
    db ? () => Promise.resolve(db) : undefined,
  );

  const marker = fingerprint ?? JSON.stringify(snapshot);

  return marker === last ? { marker } : { marker, snapshot };
}

/**
 * Runs `tasks`: stages every selected artifact task (`types`, `sql`,
 * `powersync`, `spec`, `seed`) so downstream imports read staged outputs, then
 * preflights and commits all proposed files, removals and the ownership
 * manifest in a single `FilePlan`. Keeps `env` writes separate.
 */
export async function runTasks(
  tasks: readonly GenTask[],
  options: GenOptions,
): Promise<CommandResult> {
  const staged = options.staged ?? new Map<string, string>();

  return combineResults(
    await runStagedPipeline(
      tasks,
      {
        config: options.config,
        env: options.env,
        check: options.check,
        dryRun: options.dryRun === true,
        force: options.force === true,
        paint: options.paint ?? plain,
        staged,
      },
      tasks.includes("types")
        ? () =>
            stageGen({
              ...options,
              staged,
              skipReadSets:
                (tasks.includes("sql") || options.clientOnly === true) &&
                sqlOwnsReadSets(options.config),
            })
        : undefined,
    ),
  );
}
