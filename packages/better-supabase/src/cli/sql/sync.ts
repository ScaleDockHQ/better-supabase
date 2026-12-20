import { readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlLayout } from "../../sql/index.ts";
import type { StagedTaskOutcome } from "../commands/gen-stage.ts";
import type { PlannedFile, Removal } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { ManifestEntry } from "../gen/manifest.ts";
import type { Paint } from "../style.ts";
import type { SqlFlags } from "./args.ts";
import type { DriftKind } from "./drift.ts";
import type { Now } from "./migrations.ts";

import { moduleTopics, sameBlockFile } from "../../sql/index.ts";
import { commitStagedTasks } from "../commands/gen-stage.ts";
import {
  applyPlan,
  changeLines,
  HAND_EDITED,
  handEditedError,
  planResult,
} from "../core/files.ts";
import { display } from "../core/io.ts";
import { fileDiff } from "../diff.ts";
import { planEnablePgDelta } from "../enable-pgdelta.ts";
import { contentHash, manifestPath } from "../gen/manifest.ts";
import { migrationsDir, sqlPlan, withLayoutSession } from "../sql-layout.ts";
import { readSupabaseConfig, sqlWorkflow } from "../supabase-config.ts";
import { topicPolicyFile } from "../topic-policies.ts";
import { classifyDrift, driftSummary } from "./drift.ts";
import { DATA_NEXT, planExtensionsMigration } from "./migrations.ts";
import {
  latestMigration,
  MODULES_SUFFIX,
  planLatestMigration,
  renderModuleMigration,
  sameModuleMigration,
} from "./module-migration.ts";
import { orphanedBlockFiles } from "./orphans.ts";
import { layoutFor } from "./providers.ts";
import { cacheOf, renderBlocksCached } from "./render-cache.ts";
import { guardedRemoval, moduleFile, staleModuleTests } from "./write.ts";

/**
 * Stages SQL module files, topic policies, removals and any managed migration
 * into a `StagedTaskPlan` so `gen` can publish them atomically alongside other
 * artifact tasks. `--check` returns its result directly without writing.
 */
export async function stageSqlSync(
  config: ResolvedConfig,
  args: SqlFlags,
  paint: Paint,
  now: Now,
): Promise<StagedTaskOutcome> {
  return withLayoutSession(async () =>
    stageSqlSyncBody(config, args, paint, now),
  );
}

async function stageSqlSyncBody(
  config: ResolvedConfig,
  args: SqlFlags,
  paint: Paint,
  now: Now,
): Promise<StagedTaskOutcome> {
  const blocks = config.blockNames;

  const blockLayout =
    blocks.length === 0 ? undefined : await layoutFor(config, args, blocks);

  const topics = await topicPolicyFile(
    config,
    blockLayout === undefined ? [] : moduleTopics(blocks, blockLayout),
  );

  const hasSql = blocks.length > 0 || Object.keys(config.appTables).length > 0;

  if (!hasSql && topics === undefined) {
    return {
      kind: "done",
      result: {
        code: 0,
        output: "blocks is empty; nothing to sync.",
        data: { blocks: [] },
      },
    };
  }

  const workflow = sqlWorkflow(config, await readSupabaseConfig(config.root));
  const migrations = workflow === "migrations";
  const sqlLayout = blockLayout ?? (await layoutFor(config, args, blocks));
  const dryRun = args["dry-run"] === true;

  if (args.check === true) {
    if (migrations) {
      return {
        kind: "done",
        result: await checkModuleMigration(
          config,
          sqlLayout,
          paint,
          topics?.contents,
        ),
      };
    }

    const rendered = await renderBlocksCached(
      config,
      blocks,
      sqlLayout,
      cacheOf(args),
    );

    const topicsFile =
      topics === undefined ? [] : [{ ...topics, note: "topics" }];

    const plan = sqlPlan(config, {
      regenerate: "better-supabase upgrade",
      files: [...rendered.map((file) => moduleFile(file)), ...topicsFile],
      remove: [
        ...new Set([
          ...(await orphanedBlockFiles(
            config,
            sqlLayout,
            new Set(rendered.map((file) => file.path)),
          )),
          ...(await staleModuleTests(config, blocks, sqlLayout, rendered)),
        ]),
      ].map((path) => guardedRemoval(path)),
    });

    const result = planResult(
      plan,
      await applyPlan(plan, { check: true, force: args.force === true }, paint),
      { data: { blocks } },
    );

    if (result.errorCode !== "check_failed") {
      return { kind: "done", result };
    }

    const kinds: Record<DriftKind, string[]> = {
      subjects: [],
      search: [],
      other: [],
    };

    for (const file of rendered.filter((entry) => entry.kind !== "test")) {
      const current = await readFile(
        resolve(config.root, file.path),
        "utf-8",
      ).catch(() => undefined);

      if (!sameBlockFile(current, file.contents)) {
        kinds[classifyDrift(current, file.contents)].push(
          display(config.root, file.path),
        );
      }
    }

    const summary = driftSummary(kinds);

    return {
      kind: "done",
      result:
        summary === undefined
          ? result
          : {
              ...result,
              output: [result.output, summary].filter(Boolean).join("\n\n"),
              data: { blocks, drift: kinds },
            },
    };
  }

  const rendered = hasSql
    ? await renderBlocksCached(config, blocks, sqlLayout, cacheOf(args))
    : [];

  const written = rendered.filter(
    (file) => !migrations || file.kind === "test",
  );

  const orphans =
    hasSql && !migrations
      ? await orphanedBlockFiles(
          config,
          sqlLayout,
          new Set(rendered.map((file) => file.path)),
        )
      : [];

  const staleTests = hasSql
    ? await staleModuleTests(config, blocks, sqlLayout, rendered, true)
    : [];

  const topicsPlanned: PlannedFile[] =
    topics === undefined || migrations
      ? []
      : [{ ...topics, note: "topics", owner: "sql" }];

  const baseFiles: PlannedFile[] = [
    ...written.map((file) => ({ ...moduleFile(file), owner: "sql" })),
    ...topicsPlanned,
  ];

  const removals: Removal[] = [...new Set([...orphans, ...staleTests])].map(
    (path): Removal => {
      const entry = guardedRemoval(path);

      return typeof entry === "string"
        ? { path: entry, owner: "sql" }
        : { ...entry, owner: "sql" };
    },
  );

  const pgDelta =
    hasSql && workflow === "pg-delta"
      ? await planEnablePgDelta(config.root, dryRun)
      : { lines: [] };

  const pgDeltaFiles: PlannedFile[] =
    pgDelta.file === undefined ? [] : [{ ...pgDelta.file, owner: "sql" }];

  let migrationFile: PlannedFile | undefined;
  let unchangedMigrationLine: string | undefined;

  const planSqlMigration = async (): Promise<PlannedFile | undefined> => {
    if (migrations) {
      const planned = await planLatestMigration(
        config,
        MODULES_SUFFIX,
        renderModuleMigration({
          files: rendered,
          ...(topics === undefined ? {} : { topics: topics.contents }),
        }),
        { now: now() },
      );

      unchangedMigrationLine = planned.unchangedLine;

      return planned.file;
    }

    if (!hasSql) {
      return undefined;
    }

    return planExtensionsMigration(config, rendered, now);
  };

  migrationFile = await planSqlMigration();

  const allFiles = (): PlannedFile[] => [
    ...baseFiles,
    ...(migrationFile === undefined ? [] : [migrationFile]),
    ...pgDeltaFiles,
  ];

  const manifestEntries: ManifestEntry[] = [
    ...written.map((file) => ({
      path: manifestPath(config.root, file.path),
      hash: contentHash(file.contents),
      task: "sql",
    })),
    ...topicsPlanned.map((file) => ({
      path: manifestPath(config.root, file.path),
      hash: contentHash(file.contents),
      task: "sql",
    })),
  ];

  const sqlRoot = sqlPlan(config, {
    regenerate: "better-supabase upgrade",
    files: [],
  }).root;

  const allowedRoots = [
    resolve(config.root),
    resolve(sqlRoot),
    ...(pgDelta.file === undefined ? [] : [dirname(pgDelta.file.path)]),
  ];

  const staged = new Map<string, string>();

  for (const file of baseFiles) {
    staged.set(resolve(config.root, file.path), file.contents);
  }

  const pgDeltaPath =
    pgDelta.file === undefined
      ? undefined
      : display(config.root, pgDelta.file.path);

  const dataPaths = new Set(
    written
      .filter((file) => file.kind === "data")
      .map((file) => display(config.root, file.path)),
  );

  return {
    kind: "plan",
    plan: {
      task: "sql",
      allowedRoots,
      files: allFiles(),
      remove: removals,
      manifestEntries,
      staged,
      ...(migrationFile === undefined
        ? {}
        : {
            replanMigrations: async (): Promise<readonly PlannedFile[]> => {
              migrationFile = await planSqlMigration();

              return allFiles();
            },
          }),
      finalize: (applied) => {
        const visibleChanges =
          pgDeltaPath === undefined
            ? applied.changes
            : applied.changes.filter((change) => change.file !== pgDeltaPath);

        const lines = changeLines({ ...applied, changes: visibleChanges });

        if (unchangedMigrationLine !== undefined) {
          lines.push(unchangedMigrationLine);
        }

        if (!migrations && migrationFile !== undefined && !dryRun) {
          lines.push(
            "It creates the extensions the module schemas need, so create the schema migration after it.",
          );
        }

        const edited = visibleChanges
          .filter((change) => change.reason === HAND_EDITED)
          .map((change) => change.file);

        const data =
          !dryRun &&
          visibleChanges.some(
            (change) =>
              (change.outcome === "create" || change.outcome === "update") &&
              dataPaths.has(change.file),
          );

        if (data) {
          lines.push("", DATA_NEXT);
        }

        if (pgDelta.lines.length > 0) {
          lines.push(...pgDelta.lines);
        }

        const error = edited.length === 0 ? undefined : handEditedError(edited);

        return {
          code: error === undefined ? 0 : 1,
          output: lines.join("\n"),
          ...(error === undefined
            ? {}
            : { error, errorCode: "file_conflict" as const }),
          data: { blocks },
        };
      },
    },
  };
}

export async function syncModules(
  config: ResolvedConfig,
  args: SqlFlags,
  paint: Paint,
  now: Now,
  staged?: Map<string, string>,
): Promise<CommandResult> {
  const outcome = await stageSqlSync(config, args, paint, now);

  if (outcome.kind === "done") {
    return outcome.result;
  }

  if (staged !== undefined && outcome.plan.staged !== undefined) {
    for (const [path, contents] of outcome.plan.staged) {
      staged.set(path, contents);
    }
  }

  const [committed] = await commitStagedTasks(
    config,
    [outcome.plan],
    {
      "dry-run": args["dry-run"] === true,
      force: args.force === true,
      ...(args.preserve === undefined ? {} : { preserve: [args.preserve] }),
    },
    paint,
  );

  return committed!.result;
}

/**
 * `upgrade --check` under the migrations workflow: the newest module migration
 * against what `upgrade` would write.
 */
async function checkModuleMigration(
  config: ResolvedConfig,
  sqlLayout: BlockSqlLayout,
  paint: Paint,
  topics: string | undefined,
): Promise<CommandResult> {
  const files = await renderBlocksCached(config, config.blockNames, sqlLayout);

  const expected = renderModuleMigration({
    files,
    ...(topics === undefined ? {} : { topics }),
  });

  const latest = await latestMigration(config, MODULES_SUFFIX);

  const stale: string[] = (
    await staleModuleTests(config, config.blockNames, sqlLayout, files)
  ).map((path) => display(config.root, path));

  const diffs: string[] = stale.map(
    (path) => `${path} is no longer written; \`upgrade\` removes it.`,
  );

  for (const file of files.filter((entry) => entry.kind === "test")) {
    const current = await readFile(
      resolve(config.root, file.path),
      "utf-8",
    ).catch(() => undefined);

    if (!sameBlockFile(current, file.contents)) {
      const shown = display(config.root, file.path);
      stale.push(shown);
      diffs.push(fileDiff(shown, current, file.contents, paint));
    }
  }

  if (!sameModuleMigration(latest?.text, expected)) {
    const shown =
      latest?.path ?? `${migrationsDir(config)}/<stamp>${MODULES_SUFFIX}`;

    stale.push(shown);
    diffs.push(fileDiff(shown, latest?.text, expected, paint));
  }

  return stale.length === 0
    ? {
        code: 0,
        output: "SQL module migration is up to date.",
        data: { stale },
      }
    : {
        code: 1,
        data: { stale },
        output: diffs.join("\n\n"),
        error: `Out of date: ${stale.join(", ")}. Run \`better-supabase upgrade\`, then \`supabase migration up\`.`,
        errorCode: "check_failed",
      };
}
