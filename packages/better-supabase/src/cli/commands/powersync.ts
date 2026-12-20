import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { join, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlLayout } from "../../sql/index.ts";
import type { AnyCommand } from "../core/command.ts";
import type { PlanFlags, PlannedFile } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { ManifestEntry } from "../gen/manifest.ts";
import type {
  PowerSyncChild,
  PowerSyncInstance,
  PowerSyncSubject,
} from "../powersync/streams.ts";
import type { Now } from "../sql/migrations.ts";
import type { StagedTaskOutcome } from "./gen-stage.ts";

import {
  blockReadRoles,
  parseBsbComment,
  tableTagComments,
} from "../../sql/index.ts";
import { defineCliCommand } from "../core/command.ts";
import { PLAN_ARGS, planResult } from "../core/files.ts";
import { commandMeta } from "../core/manifest.ts";
import { contentHash, manifestPath } from "../gen/manifest.ts";
import { projectionsOf } from "../powersync/projection.ts";
import {
  isPowerSyncBlock,
  POWERSYNC_BLOCKS,
  powersyncOutput,
  publicationDeclaration,
  publicationSql,
} from "../powersync/streams.ts";
import {
  appSchemaTexts,
  migrationsDir,
  schemasDirOf,
  snapshotColumnTypes,
} from "../sql-layout.ts";
import { hasMigrationSuffix, migrationFile } from "../sql/migration-names.ts";
import { layoutFor } from "../sql/providers.ts";
import { renderBlocksCached } from "../sql/render-cache.ts";
import { plain } from "../style.ts";
import { subjectFromTag } from "../subject-tag.ts";
import { commitStagedTasks } from "./gen-stage.ts";

const ARGS = {
  instance: {
    type: "string",
    description:
      "Block instances to sync, comma separated. Defaults to gen.powersync.instances",
    valueHint: "keys",
  },
  out: {
    type: "string",
    description:
      "Folder for sync-streams.yaml and schema.ts. Defaults to gen.powersync.out, then powersync",
    valueHint: "dir",
  },
  ...PLAN_ARGS,
} as const;

/** `--instance`, `--out` and the plan flags. */
export interface PowerSyncFlags extends PlanFlags {
  readonly instance?: string | undefined;
  readonly out?: string | undefined;
}

const PUBLICATION_SUFFIX = "_powersync_publication.sql";

const REGENERATE = "better-supabase powersync streams";

/** The qualified app tables `blocks.<key>.tables` maps the instance onto. */
function mappedTables(config: ResolvedConfig, key: string): string[] {
  const { tables, schema } = config.instances[key]?.config ?? {};

  return Object.values(tables ?? {}).flatMap((name) => {
    if (typeof name !== "string") {
      return [];
    }

    if (name.includes(".")) {
      return [name];
    }

    return typeof schema === "string" ? [`${schema}.${name}`] : [];
  });
}

function instancesOf(
  config: ResolvedConfig,
  keys: readonly string[],
): PowerSyncInstance[] | string {
  const instances: PowerSyncInstance[] = [];

  for (const key of keys) {
    const block = config.instances[key]?.block;

    if (block === undefined) {
      return `${key} is not a block in the config.`;
    }

    if (!isPowerSyncBlock(block)) {
      return `${key} installs ${block}, which can't sync yet. PowerSync syncs ${POWERSYNC_BLOCKS.slice(0, -1).join(", ")} and ${POWERSYNC_BLOCKS.at(-1)}.`;
    }

    instances.push({ key, block });
  }

  return instances;
}

const PUBLISHED = [
  /alter publication powersync add table ((?:"(?:[^"]|"")+"|[a-z_][a-z0-9_$]*)\.(?:"(?:[^"]|"")+"|[a-z_][a-z0-9_$]*))/g,
  /create publication powersync for table ([^;]+);/g,
  /\('((?:[^']|'')+)'\)/g,
];

const unquote = (part: string): string =>
  part.startsWith('"') ? part.slice(1, -1).replaceAll('""', '"') : part;

/** The `schema.table` names an earlier publication migration added. */
function publishedBy(sql: string): Set<string> {
  const found = new Set<string>();

  for (const pattern of PUBLISHED) {
    for (const match of sql.matchAll(pattern)) {
      for (const table of match[1]!.split(",")) {
        found.add(
          table
            .trim()
            .replaceAll("''", "'")
            .split(".")
            .map((part) => unquote(part.trim()))
            .join("."),
        );
      }
    }
  }

  return found;
}

/**
 * The publication migration: `create publication` the first time, then one that
 * adds the tables no earlier migration added. A pushed migration is never
 * rewritten, so a change gets a new one.
 */
async function publicationMigration(
  config: ResolvedConfig,
  tables: readonly string[],
  now: Now,
): Promise<PlannedFile | undefined> {
  const dir = resolve(config.root, migrationsDir(config));
  const names = existsSync(dir) ? (await readdir(dir)).toSorted() : [];

  const earlier = names.filter((name) =>
    hasMigrationSuffix(name, PUBLICATION_SUFFIX),
  );

  const published =
    earlier.length === 0
      ? undefined
      : new Set(
          (
            await Promise.all(
              earlier.map((name) => readFile(join(dir, name), "utf-8")),
            )
          ).flatMap((sql) => [...publishedBy(sql)]),
        );

  const sql = publicationSql(tables, published);

  return sql === undefined
    ? undefined
    : {
        path: join(
          dir,
          (await migrationFile(names, now(), PUBLICATION_SUFFIX, sql)).name,
        ),
        contents: sql,
        policy: "create",
        note: "adds the tables to the powersync publication",
      };
}

/**
 * By attachments or care instance, the roles whose keys grant its `read`
 * permission, when access runs on the `roles` model.
 */
function getRolesOf(
  config: ResolvedConfig,
  layout: BlockSqlLayout,
  instances: readonly PowerSyncInstance[],
): Map<string, readonly string[]> {
  return new Map(
    instances.flatMap((instance) => {
      if (
        instance.block !== "attachments" &&
        instance.block !== "observations" &&
        instance.block !== "medications" &&
        instance.block !== "activities"
      ) {
        return [];
      }

      const roles = blockReadRoles(
        instance.block,
        layout,
        config.blockNames,
        instance.key,
      );

      if (roles === undefined) {
        return [];
      }

      return [[instance.key, roles] as const];
    }),
  );
}

/**
 * The app's subjects by type, from the `@bsb subject` tags of its schema files
 * (a `subjects.<type>` entry in the config wins over its tag).
 */
function subjectsOf(
  config: ResolvedConfig,
  app: readonly { readonly text: string }[],
): Map<string, PowerSyncSubject> {
  const found = new Map<string, PowerSyncSubject>();

  for (const { text } of app) {
    for (const comment of tableTagComments(text)) {
      const tag = parseBsbComment(comment.comment).tags.find(
        (each) => each.name === "subject",
      );

      if (tag === undefined) {
        continue;
      }

      const type =
        typeof tag.args["type"] === "string" ? tag.args["type"] : comment.name;

      const subject = {
        ...subjectFromTag(tag.args, comment.name),
        ...config.subjects[type],
      };

      found.set(type, {
        table: `${comment.schema}.${comment.name}`,
        id: subject.id ?? "id",
        tenant: subject.tenant ?? "organization_id",
        ...(subject.deletedAt === undefined
          ? {}
          : { deletedAt: subject.deletedAt }),
      });
    }
  }

  return found;
}

/**
 * Stages `sync-streams.yaml`, `schema.ts`, publication declaration and
 * publication migration so `gen` can publish them atomically with other tasks.
 */
export async function stagePowerSync(
  config: ResolvedConfig,
  args: PowerSyncFlags,
  now: Now = () => new Date(),
): Promise<StagedTaskOutcome> {
  const settings = config.gen.powersync;

  const keys =
    args.instance === undefined
      ? (settings?.instances ?? [])
      : args.instance
          .split(",")
          .map((key) => key.trim())
          .filter(Boolean);

  const packs = settings?.packs ?? [];

  if (keys.length === 0 && packs.length === 0) {
    return {
      kind: "done",
      result: {
        code: 1,
        errorCode: "config_invalid",
        error:
          "Name the block instances to sync: set gen.powersync.instances or gen.powersync.packs, or pass --instance notifications.",
      },
    };
  }

  const instances = instancesOf(config, keys);

  if (typeof instances === "string") {
    return {
      kind: "done",
      result: { code: 1, errorCode: "config_invalid", error: instances },
    };
  }

  const mapped = Object.keys(config.instances).map(
    (key) => [key, mappedTables(config, key)] as const,
  );

  const types = await snapshotColumnTypes(
    config,
    mapped.flatMap(([, tables]) => tables),
  );

  const own = new Map(
    mapped.map(([key, tables]) => [
      key,
      new Map(
        tables.flatMap((table) => {
          const columns = types.get(table);

          return columns === undefined ? [] : [[table, columns] as const];
        }),
      ),
    ]),
  );

  const childConfig = settings?.children ?? [];

  const childTypes = await snapshotColumnTypes(
    config,
    childConfig.map(({ table }) => table),
  );

  const children: PowerSyncChild[] = childConfig.map((child) => ({
    ...child,
    columns: childTypes.get(child.table) ?? new Map(),
  }));

  const layout = await layoutFor(config, {}, config.blockNames);
  const app = await appSchemaTexts(config);
  let output: Awaited<ReturnType<typeof powersyncOutput>>;

  try {
    output = await powersyncOutput({
      // The app's own files carry the columns it adds to block tables.
      files: [
        ...(await renderBlocksCached(config, config.blockNames, layout)),
        ...app.map(({ path, text }) => ({
          path,
          module: "app",
          kind: "schema" as const,
          contents: text,
        })),
      ],
      instances,
      own,
      readRoles: getRolesOf(config, layout, instances),
      projections: await projectionsOf(app),
      subjects: subjectsOf(config, app),
      children,
      packs,
      layout,
      installed: config.blockNames,
      importFrom: settings?.import ?? "@powersync/common",
    });
  } catch (cause) {
    return {
      kind: "done",
      result: {
        code: 1,
        errorCode: "config_invalid",
        error: cause instanceof Error ? cause.message : String(cause),
      },
    };
  }

  const out = resolve(config.root, args.out ?? settings?.out ?? "powersync");
  let migration = await publicationMigration(config, output.published, now);

  const schemasDir = resolve(config.root, await schemasDirOf(config));

  // A repo on declarative schemas declares the publication there too, or the
  // strict coverage sync would drop it.
  const declaration: PlannedFile[] =
    existsSync(schemasDir) && output.published.length > 0
      ? [
          {
            path: join(schemasDir, "powersync_publication.sql"),
            contents: publicationDeclaration(output.published),
            policy: "generated",
            note: "declares the powersync publication",
            owner: "powersync",
          },
        ]
      : [];

  const nonMigrationFiles: PlannedFile[] = [
    ...declaration,
    {
      path: join(out, "sync-streams.yaml"),
      contents: output.streams,
      owner: "powersync",
    },
    {
      path: join(out, "schema.ts"),
      contents: output.schema,
      owner: "powersync",
    },
  ];

  const allFiles = (): PlannedFile[] => [
    ...nonMigrationFiles,
    ...(migration === undefined ? [] : [{ ...migration, owner: "powersync" }]),
  ];

  const manifestEntries: ManifestEntry[] = nonMigrationFiles.map((file) => ({
    path: manifestPath(config.root, file.path),
    hash: contentHash(file.contents),
    task: "powersync",
  }));

  const staged = new Map<string, string>(
    nonMigrationFiles.map((file) => [
      resolve(config.root, file.path),
      file.contents,
    ]),
  );

  const plan = { root: config.root, regenerate: REGENERATE, files: allFiles() };

  return {
    kind: "plan",
    plan: {
      task: "powersync",
      allowedRoots: [config.root],
      files: allFiles(),
      manifestEntries,
      staged,
      ...(migration === undefined
        ? {}
        : {
            replanMigrations: async (): Promise<readonly PlannedFile[]> => {
              migration = await publicationMigration(
                config,
                output.published,
                now,
              );

              return allFiles();
            },
          }),
      finalize: (applied) =>
        planResult(plan, applied, {
          data: {
            instances: keys,
            tables: output.tables,
            children: output.children,
            packs: output.packs,
          },
        }),
    },
  };
}

/**
 * Writes `sync-streams.yaml` and `schema.ts` for the synced block instances,
 * and a migration that adds their tables to the `powersync` publication.
 */
export async function runPowerSync(
  config: ResolvedConfig,
  args: PowerSyncFlags,
  now: Now = () => new Date(),
): Promise<CommandResult> {
  const outcome = await stagePowerSync(config, args, now);

  if (outcome.kind === "done") {
    return outcome.result;
  }

  const [committed] = await commitStagedTasks(
    config,
    [outcome.plan],
    args,
    plain,
  );

  return committed!.result;
}

export const powersyncStreamsCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("powersync streams"),
  args: ARGS,
  run: (args, { config }) => runPowerSync(config, args),
});
