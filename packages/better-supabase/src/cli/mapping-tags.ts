import type { ResolvedConfig } from "../config/index.ts";

import { withBlockSubjects } from "../config/index.ts";
import { parseBsbComment } from "../sql/bsb-tags.ts";
import { SQL_MODULES } from "../sql/index.ts";
import { factsOf } from "./schema-reader/index.ts";
import { columnTagComments } from "./tag-comments.ts";

/**
 * The `tables` and `columns` entries that `@bsb` tags in the app's files give
 * (ADR 1190).
 */
export interface MappingTags {
  /** Block to logical table to `schema.table`. */
  readonly tables: Readonly<Record<string, Readonly<Record<string, string>>>>;
  /** Block to logical table to logical column to column name. */
  readonly columns: Readonly<
    Record<string, Readonly<Record<string, Readonly<Record<string, string>>>>>
  >;
}

/**
 * The value of a `name=value` tag, which `@bsb block-table=memberships.members`
 * writes as the tag name.
 */
const tagValue = (comment: string, name: string): string | undefined =>
  parseBsbComment(comment)
    .tags.find((tag) => tag.name.startsWith(`${name}=`))
    ?.name.slice(name.length + 1);

/**
 * `@bsb block-table=<block>.<table>` on a table comment maps the logical table
 * to the app's table; `@bsb column=<logical>` on a column of that table maps
 * the logical column. Config entries win over a tag. The texts are read first
 * with `primeSchemaFacts`.
 */
export function mappingTagsOf(
  texts: readonly string[],
  schemas: readonly string[],
): MappingTags {
  const tables: Record<string, Record<string, string>> = {};
  const columns: Record<string, Record<string, Record<string, string>>> = {};
  const owner = new Map<string, readonly [string, string]>();

  for (const text of texts) {
    for (const comment of factsOf(text).comments) {
      if (comment.target !== "table") {
        continue;
      }

      const [schema = "public", name = ""] = comment.name.split(".");
      const value = tagValue(comment.text, "block-table");
      const [block, logical, ...rest] = value?.split(".") ?? [];

      if (
        block === undefined ||
        logical === undefined ||
        rest.length > 0 ||
        !schemas.includes(schema)
      ) {
        continue;
      }

      const table = `${schema}.${name}`;

      owner.set(table, [block, logical]);
      (tables[block] ??= {})[logical] = table;
    }
  }

  for (const text of texts) {
    for (const found of columnTagComments(text)) {
      const logical = tagValue(found.comment, "column");
      const mapped = owner.get(`${found.schema}.${found.name}`);

      if (logical !== undefined && mapped !== undefined) {
        const [block, table] = mapped;

        ((columns[block] ??= {})[table] ??= {})[logical] = found.column;
      }
    }
  }

  return { tables, columns };
}

const merged = (
  entry: object | undefined,
  block: string,
  tags: MappingTags,
): object => {
  // SAFETY: the entry is a config block entry; the optional reads below check each field.
  const config = (entry ?? {}) as {
    readonly tables?: Readonly<Record<string, unknown>>;
    readonly columns?: Readonly<
      Record<string, Readonly<Record<string, unknown>>>
    >;
  };

  const columns: Record<string, unknown> = { ...tags.columns[block] };

  for (const [table, own] of Object.entries(config.columns ?? {})) {
    columns[table] = { ...tags.columns[block]?.[table], ...own };
  }

  // A block with only `block-table` tags gets no `columns`: an empty object
  // would read as a config entry, which BS427 reports.
  return {
    ...config,
    tables: { ...tags.tables[block], ...config.tables },
    ...(Object.keys(columns).length === 0 ? {} : { columns }),
  };
};

/**
 * `modules` and `instances` with the tagged mappings under each block's own
 * `tables` and `columns` entries. A config that lists its blocks by name
 * resolves to empty `modules`, so each default instance gets the entry the
 * keyed form has. A composite block gets none: it has no SQL module of its own,
 * and the renderer refuses an entry without one.
 */
export function withMappingTags<
  Modules extends Readonly<Record<string, object | undefined>>,
  Instances extends Readonly<
    Record<string, { readonly block: string; readonly config: object }>
  >,
>(
  modules: Modules,
  instances: Instances,
  tags: MappingTags,
): { readonly modules: Modules; readonly instances: Instances } {
  const tagged = new Set([
    ...Object.keys(tags.tables),
    ...Object.keys(tags.columns),
  ]);

  if (tagged.size === 0) {
    return { modules, instances };
  }

  const entries: Readonly<Record<string, object | undefined>> = {
    ...Object.fromEntries(
      Object.entries(instances)
        .filter(
          ([name, instance]) =>
            name === instance.block && Object.hasOwn(SQL_MODULES, name),
        )
        .map(([name, instance]) => [name, instance.config]),
    ),
    ...modules,
  };

  return {
    // SAFETY: `merged` keeps every key of the entry and adds `tables` and
    // `columns`; an added entry is the config of that block's own instance.
    modules: Object.fromEntries(
      Object.entries(entries).map(([name, entry]) => [
        name,
        tagged.has(name) ? merged(entry, name, tags) : entry,
      ]),
    ) as Modules,
    // SAFETY: as above, for the instance's own config.
    instances: Object.fromEntries(
      Object.entries(instances).map(([name, instance]) => [
        name,
        tagged.has(instance.block) && name === instance.block
          ? { ...instance, config: merged(instance.config, name, tags) }
          : instance,
      ]),
    ) as Instances,
  };
}

/**
 * `config` with the tagged mappings under its blocks and their default
 * instances, so `gen` writes the same slices as with the entries in the config.
 * The same object when there are no tags.
 */
export function configWithMappingTags<
  Config extends {
    readonly blocks: Readonly<Record<string, object | undefined>>;
    readonly instances: Readonly<
      Record<string, { readonly block: string; readonly config: object }>
    >;
  },
>(config: Config, tags: MappingTags): Config {
  const { modules, instances } = withMappingTags(
    config.blocks,
    config.instances,
    tags,
  );

  return modules === config.blocks && instances === config.instances
    ? config
    : { ...config, blocks: modules, instances };
}

/**
 * The resolved config with the tagged mappings under its blocks, its default
 * instances and the record types the blocks register, so every reader of the
 * config sees a tagged table as it sees a config entry: a block's own render,
 * and the blocks that reach another block's table through the record type
 * registry (ADR 1190, amended by ADR 1358). Config entries win over a tag. The
 * same object when there are no tags.
 */
export function resolvedWithMappingTags(
  config: ResolvedConfig,
  tags: MappingTags,
): ResolvedConfig {
  const next = configWithMappingTags(config, tags);

  if (next === config) {
    return config;
  }

  const register = (
    subjects: ResolvedConfig["subjects"],
    blocks: ResolvedConfig["blocks"],
  ): ResolvedConfig["subjects"] =>
    withBlockSubjects(
      subjects,
      config.blockNames,
      blocks,
      config.sql.tenantColumn,
      config.authorization?.actionKeys,
    );

  // The registry holds the blocks' types, then the app's; rebuilding the
  // blocks' part from the tagged blocks keeps the app's entries as they are.
  const registered = new Set(Object.keys(register({}, config.blocks)));

  const own = Object.fromEntries(
    Object.entries(config.subjects).filter(([type]) => !registered.has(type)),
  );

  return { ...next, subjects: register(own, next.blocks) };
}
