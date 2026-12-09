import type { EntityNoun, EntityRename } from "../core/entity-naming.ts";
import type { BlockSqlNames } from "../sql/context.ts";
import type { AuthorizationActionKeys } from "./authorization.ts";
import type { AnyBlocksConfig } from "./blocks.ts";
import type { SubjectConfig, SubjectsConfig } from "./types/subjects.ts";

import { PRESET_CATALOG } from "../preset/catalog.generated.ts";
import { clientFunctions } from "../sql/client-functions.ts";
import { resolveNames } from "../sql/resolved-names.ts";
import { blockColumnName } from "../sql/tenant-column.ts";
import { resolveBlock } from "./blocks.ts";

const CATALOG = new Map(
  PRESET_CATALOG.blocks.map((block) => [block.name, block]),
);

/** `names` and every block they require, from the catalog, in order. */
function withRequired(names: readonly string[]): readonly string[] {
  const found = new Set<string>();

  const add = (name: string): void => {
    if (found.has(name)) {
      return;
    }

    found.add(name);

    for (const required of CATALOG.get(name)?.requires ?? []) {
      add(required);
    }
  };

  for (const name of names) {
    add(name);
  }

  return [...found];
}

const PLACEHOLDER = /\{([^{}]*)\}/g;

/** One installed module's names under `blocks`, from the catalog. */
function catalogNames(module: string): BlockSqlNames | undefined {
  const entities = CATALOG.get(module)?.entities;

  return entities === undefined
    ? undefined
    : { tables: entities.tables, entities: entities.specs };
}

/**
 * The entities `blocks.<module>.names` gives a new name, such as `task` to
 * `task`, for the block's TypeScript client (`blocks.generated.ts`). Empty when
 * the module renames none.
 */
export function blockEntityRenames(
  module: string,
  blocks: AnyBlocksConfig,
): readonly EntityRename[] {
  const names = catalogNames(module);

  if (names === undefined) {
    return [];
  }

  return Object.values(resolveNames(module, names, blocks).entities)
    .filter(
      (entity) =>
        !entity.global &&
        (entity.to.singular !== entity.from.singular ||
          entity.to.plural !== entity.from.plural),
    )
    .map((entity) => ({ from: entity.from, to: entity.to }));
}

/**
 * The renames `module`'s event types start from: a renamed entity's current
 * singular to the config's name (`task` to `ticket`), since its events name the
 * current singular. Empty when no renamed entity changed its singular.
 */
export function blockEventRenames(
  module: string,
  blocks: AnyBlocksConfig,
): readonly EntityRename[] {
  const names = catalogNames(module);

  return names === undefined
    ? []
    : resolveNames(module, names, blocks).eventRenames;
}

/**
 * The SQL name of each client function of `module` that the entity renames
 * write under another noun: with `tasks: { names: { task: "ticket" } }`,
 * `create_task` is `create_ticket`. Empty when no entity is renamed.
 */
export function blockFormerFunctions(
  module: string,
  blocks: AnyBlocksConfig,
): Readonly<Record<string, string>> {
  const names = catalogNames(module);

  if (names === undefined) {
    return {};
  }

  const resolved = resolveNames(module, names, blocks);

  if (!resolved.entityNaming.renamed) {
    return {};
  }

  return Object.fromEntries(
    clientFunctions(module).flatMap((name) => {
      const written = resolved.naming.rename(name);

      return resolved.entityNaming.rename(name) === name || written === name
        ? []
        : [[name, written]];
    }),
  );
}

/** One installed block's entity under the name the config gives it. */
export interface BlockEntity {
  /** The entity's key in the block's manifest: its default singular noun. */
  readonly key: string;
  readonly from: EntityNoun;
  readonly to: EntityNoun;
  readonly primary: boolean;
  /**
   * The table that holds it as the SQL writes it (`tasks`, or the
   * `blocks.<name>.tables` mapping), or undefined when it has none.
   */
  readonly table: string | undefined;
  /** `blocks.<name>.names.<entity>.url`, with column placeholders. */
  readonly url: string | undefined;
}

/** The entities one installed block declares, with their final names. */
export function blockEntities(
  module: string,
  blocks: AnyBlocksConfig,
): readonly BlockEntity[] {
  const names = catalogNames(module);

  if (names === undefined) {
    return [];
  }

  const resolved = resolveNames(module, names, blocks);
  const mapped = resolveBlock(blocks[module]).tables;

  return Object.values(resolved.entities).map((entity) => {
    const logical = entity.table;
    const spec = logical === undefined ? undefined : names.tables[logical];
    const target = logical === undefined ? undefined : mapped[logical];

    const table =
      logical === undefined || spec === undefined || target === null
        ? undefined
        : (target ?? resolved.naming.rename(spec.name));

    return {
      key: entity.key,
      from: entity.from,
      to: entity.to,
      primary: entity.primary,
      table,
      url: entity.url,
    };
  });
}

/**
 * Where a block record type's permission key comes from, most specific first:
 * the app's `blocks.<name>.permissions` entry, the provider's
 * `actionKeys.recordTypes.<type>`, the provider's `actionKeys.blocks.<name>`,
 * then the block's default.
 */
export type SubjectKeySource = "config" | "recordType" | "block" | "default";

/** One block record type with the source of each of its permission keys. */
interface BlockSubject {
  readonly entry: SubjectConfig;
  readonly sources: Readonly<Record<string, SubjectKeySource>>;
}

/**
 * The subjects one installed block registers, keyed by renamed entity. Each
 * action's key resolves in one place, most specific first: the block's own
 * `permissions` entry, the provider's `actionKeys.recordTypes.<type>.<action>`,
 * the provider's `actionKeys.blocks.<block>.<action>`, then the block's
 * default. The record type's key beats the block's.
 */
export function subjectsOf(
  module: string,
  blocks: AnyBlocksConfig,
  tenantColumn?: string,
  actionKeys?: AuthorizationActionKeys,
): Readonly<Record<string, SubjectConfig>> {
  return Object.fromEntries(
    Object.entries(blockSubjects(module, blocks, tenantColumn, actionKeys)).map(
      ([type, { entry }]) => [type, entry],
    ),
  );
}

/**
 * The source of each permission key of every record type the installed blocks
 * register, by type and action, for `config actions`.
 */
export function blockSubjectKeySources(
  blockNames: readonly string[],
  blocks: AnyBlocksConfig,
  actionKeys?: AuthorizationActionKeys,
): Readonly<Record<string, Readonly<Record<string, SubjectKeySource>>>> {
  return Object.fromEntries(
    withRequired(blockNames).flatMap((module) =>
      Object.entries(blockSubjects(module, blocks, undefined, actionKeys)).map(
        ([type, { sources }]) => [type, sources],
      ),
    ),
  );
}

function blockSubjects(
  module: string,
  blocks: AnyBlocksConfig,
  tenantColumn: string | undefined,
  actionKeys: AuthorizationActionKeys | undefined,
): Readonly<Record<string, BlockSubject>> {
  const entities = CATALOG.get(module)?.entities;
  const names = catalogNames(module);
  const config = resolveBlock(blocks[module]);

  if (
    entities === undefined ||
    names === undefined ||
    config.mode === "custom"
  ) {
    return {};
  }

  const resolved = resolveNames(module, names, blocks);

  const keyOf = (
    type: string,
    action: string,
    blockAction: string,
  ): readonly [string, SubjectKeySource] => {
    const app = config.permissions[blockAction];
    const recordType = actionKeys?.recordTypes?.[type]?.[action];
    const block = actionKeys?.blocks?.[module]?.[blockAction];

    if (app !== undefined) {
      return [app, "config"];
    }

    if (recordType !== undefined) {
      return [recordType, "recordType"];
    }

    return block === undefined
      ? [
          resolved.entityNaming.rename(
            entities.keys[blockAction] ?? `${module}.${blockAction}`,
          ),
          "default",
        ]
      : [block, "block"];
  };

  return Object.fromEntries(
    Object.values(resolved.entities).flatMap((entity) => {
      const subject = entity.subject;

      const table =
        entity.table === undefined ? undefined : names.tables[entity.table];

      const mapped =
        entity.table === undefined ? undefined : config.tables[entity.table];

      if (
        subject === undefined ||
        entity.table === undefined ||
        table === undefined ||
        mapped === null
      ) {
        return [];
      }

      const logical = entity.table;

      const column = (name: string): string =>
        config.columns[logical]?.[name] ??
        blockColumnName(
          { module, table: logical },
          table.columns,
          table.columns[name] ?? name,
          tenantColumn,
          (each) => resolved.naming.rename(each),
        );

      const titled = (key: string): string =>
        config.columns[logical]?.[key] === null &&
        subject.fallbackTitle !== undefined
          ? column(subject.fallbackTitle)
          : column(key);

      const name = mapped ?? resolved.naming.rename(table.name);

      const url = entity.url ?? subject.url;

      const type = entity.to.singular;

      const keys = Object.fromEntries(
        Object.entries(subject.permissions).map(
          ([action, blockAction]) =>
            [action, keyOf(type, action, blockAction)] as const,
        ),
      );

      const entry: SubjectConfig = {
        table: name.includes(".") ? name : `${config.schema}.${name}`,
        idType: "uuid",
        tenant: column("tenant"),
        title: titled(subject.title),
        permissions: Object.fromEntries(
          Object.entries(keys).map(([action, [key]]) => [action, key]),
        ),
        ...(subject.deletedAt === undefined
          ? {}
          : { deletedAt: column(subject.deletedAt) }),
        ...(subject.template === undefined ||
        config.options["templates"] !== true
          ? {}
          : { template: column(subject.template) }),
        ...(subject.rank === undefined
          ? {}
          : {
              rank: {
                column: column(subject.rank.column),
                group: column(subject.rank.group),
              },
            }),
        ...(subject.search === undefined
          ? {}
          : {
              search: {
                title: titled(subject.search.title),
                body: subject.search.body
                  .filter((name) => config.columns[logical]?.[name] !== null)
                  .map(column),
              },
            }),
        ...(url === undefined
          ? {}
          : {
              url: url.replaceAll(
                PLACEHOLDER,
                (_, placeholder: string) => `{${column(placeholder)}}`,
              ),
            }),
        ...(subject.cascade === true ? { cascade: true } : {}),
        ...(subject.history === undefined
          ? {}
          : { history: subject.history.map(column) }),
        ...entity.subjectSettings,
      };

      const sources = Object.fromEntries(
        Object.entries(keys).map(([action, [, source]]) => [action, source]),
      );

      return [[type, { entry, sources }]];
    }),
  );
}

/**
 * The entities of every installed block that registers one (work items, deals,
 * companies and people, products, employees), under their renamed type, then
 * `subjects`. Throws when `subjects` already has a block's type.
 */
/** The subject types one installed block registers, by renamed entity. */
export function blockSubjectTypes(
  module: string,
  blocks: AnyBlocksConfig,
): readonly string[] {
  return Object.keys(subjectsOf(module, blocks));
}

/**
 * The record types the installed blocks and the blocks they require register,
 * as `withBlockSubjects` adds them: no config file writes these.
 */
export function registeredSubjectTypes(
  blockNames: readonly string[],
  blocks: AnyBlocksConfig,
): ReadonlySet<string> {
  return new Set(
    withRequired(blockNames).flatMap((module) =>
      blockSubjectTypes(module, blocks),
    ),
  );
}

export function withBlockSubjects(
  subjects: SubjectsConfig,
  blockNames: readonly string[],
  blocks: AnyBlocksConfig,
  tenantColumn?: string,
  actionKeys?: AuthorizationActionKeys,
): SubjectsConfig {
  const merged: Record<string, SubjectConfig> = {};

  for (const module of withRequired(blockNames)) {
    for (const [type, entry] of Object.entries(
      subjectsOf(module, blocks, tenantColumn, actionKeys),
    )) {
      if (Object.hasOwn(subjects, type)) {
        throw new TypeError(
          `records.${type}: the ${module} block registers "${type}" itself; remove records.${type}, or set blocks.${module}.names.<entity>.subject to false to keep your own`,
        );
      }

      merged[type] = entry;
    }
  }

  return { ...merged, ...subjects };
}

export function installedBlockSubjects(
  subjects: SubjectsConfig,
  installed: readonly string[],
  blocks: AnyBlocksConfig,
): SubjectsConfig {
  const dropped = new Set(
    withRequired(installed)
      .filter((module) => !installed.includes(module))
      .flatMap((module) => blockSubjectTypes(module, blocks)),
  );

  return dropped.size === 0
    ? subjects
    : Object.fromEntries(
        Object.entries(subjects).filter(([type]) => !dropped.has(type)),
      );
}
