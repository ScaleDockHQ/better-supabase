/* oxlint-disable eslint/max-lines -- resolved table shares add lines past the limit. 1 finding. */
import type {
  GeneratorBlock,
  GeneratorModel,
  ResolvedConfig,
} from "../../config/index.ts";
import type {
  Casing,
  ClaimsMeta,
  ColumnMeta,
  FunctionMeta,
  FunctionSignature,
  RealtimeTableMeta,
  RelationMeta,
  SchemaMeta,
  TableMeta,
} from "../../index.ts";
import type { GeneratorMetadata } from "../introspect/typegen.ts";
import type { Catalog, CatalogTable, Snapshot } from "../introspect/types.ts";
import type {
  ColumnModel,
  DraftTable,
  EnumModel,
  FunctionModel,
  JsonImport,
  ModelContext,
  RelationModel,
  TableModel,
} from "./model-types.ts";

import { DEFAULT_CLAIMS, tenantClaimPaths } from "../../config/index.ts";
import { toCamel } from "../../index.ts";
import { resolveProviderSql } from "../../sql/index.ts";
import { claimMarkerOverrides } from "../authorization.ts";
import { CliError } from "../core/errors.ts";
import { isRecord } from "../guards.ts";
import { toCatalog } from "../introspect/catalog.ts";
import { domainIndex } from "../introspect/domains.ts";
import { restrictSchemas, tsTypeOf } from "../introspect/typegen.ts";
import { moduleRefOf } from "../module-schemas.ts";
import { commentMeta } from "./comment.ts";
import {
  columnFields,
  columnResolution,
  recordUnmapped,
} from "./composites.ts";
import {
  bootstrapMeta,
  declaredTableShares,
  functionSharesMeta,
} from "./function-meta.ts";
import { buildFunctions } from "./model-functions.ts";
import {
  buildRelations,
  collapseCompositeAliases,
  namingColumns,
} from "./model-relations.ts";
import {
  APP_COLUMN_UDT,
  CODEC_TYPE,
  applyCasing,
  codecFor,
  enumType,
} from "./model-types.ts";
import {
  arrayOf,
  configFor,
  identifier,
  isJsonUdt,
  parseCheckNotNull,
  parseCheckUnion,
  pascal,
} from "./shared.ts";
import { standardSchemaJson } from "./standard-schema-json.ts";

export type { ColumnModel, FunctionModel } from "./model-types.ts";

const SOFT_DELETE_UDTS = new Set(["timestamptz", "timestamp"]);

/** The overloads of each function name, in model order. */
export function functionGroups(
  functions: readonly FunctionModel[],
): Map<string, FunctionModel[]> {
  const groups = new Map<string, FunctionModel[]>();

  for (const fn of functions) {
    const group = groups.get(fn.key);

    if (group) {
      group.push(fn);
    } else {
      groups.set(fn.key, [fn]);
    }
  }

  return groups;
}

function signatureOf(fn: FunctionModel): FunctionSignature {
  const { name: _name, schema: _schema, ...signature } = fn.meta;

  return {
    ...signature,
    args: signature.args.map((arg, index) =>
      fn.args[index]?.optional ? { ...arg, optional: true } : arg,
    ),
  };
}

export interface Model {
  readonly tables: readonly TableModel[];
  readonly enums: readonly EnumModel[];
  readonly functions: readonly FunctionModel[];
  readonly jsonImports: readonly JsonImport[];
  readonly meta: SchemaMeta;
  readonly config: ResolvedConfig;
  readonly catalog: Catalog;
  /** Typegen metadata restricted to the configured schemas. */
  readonly introspection: GeneratorMetadata;
  /** Config entries that matched nothing in the schema. */
  readonly warnings: readonly string[];
  /** Hints about the schema, such as nullable `returns table` columns. */
  readonly notices: readonly string[];
}

function tableKey(
  table: CatalogTable,
  casing: Casing,
  schemas: readonly string[],
): string {
  const base = applyCasing(table.name, casing);

  if (schemas.length === 1 || table.schema === "public") {
    return base;
  }

  return applyCasing(`${table.schema}_${table.name}`, casing);
}

const TEXT_UDTS = new Set(["text", "varchar", "bpchar"]);

/**
 * `config.storagePaths` resolved to bucket ids, with a check that every key is
 * used.
 */
function numberedColumnsOf(
  config: ResolvedConfig,
): ReadonlyMap<string, ReadonlySet<string>> {
  const columns = new Map<string, Set<string>>();
  const block = config.blocks["numbering"];

  if (
    !config.blockNames.includes("numbering") ||
    block?.mode === "custom" ||
    !isRecord(block?.options?.["entities"])
  ) {
    return columns;
  }

  for (const entry of Object.values(block.options["entities"])) {
    if (
      !isRecord(entry) ||
      typeof entry["table"] !== "string" ||
      typeof entry["column"] !== "string"
    ) {
      continue;
    }

    const key = entry["table"].includes(".")
      ? entry["table"]
      : `public.${entry["table"]}`;

    const set = columns.get(key) ?? new Set<string>();
    set.add(entry["column"]);

    if (typeof entry["sequenceColumn"] === "string") {
      set.add(entry["sequenceColumn"]);
    }

    columns.set(key, set);
  }

  return columns;
}

function storagePathsOf(config: ResolvedConfig) {
  const bucketId = (name: string): string => {
    const bucket = config.buckets[name];

    if (!bucket) {
      return name;
    }

    return (
      bucket.id ?? name.replaceAll(/[A-Z]/g, (char) => `-${char.toLowerCase()}`)
    );
  };

  const unused = new Set(Object.keys(config.storagePaths));

  return {
    lookup(schema: string, table: string, column: string, udt: string) {
      const key = [`${schema}.${table}.${column}`, `${table}.${column}`].find(
        (candidate) => candidate in config.storagePaths,
      );

      if (key === undefined) {
        return;
      }

      unused.delete(key);

      if (!TEXT_UDTS.has(udt)) {
        throw new TypeError(
          `storagePaths["${key}"]: ${schema}.${table}.${column} is ${udt}, not a text column`,
        );
      }

      // SAFETY: the check above found this key in storagePaths, whose values are strings.
      return bucketId(config.storagePaths[key]!);
    },
    assertUsed(): void {
      const [first] = unused;

      if (first !== undefined) {
        throw new TypeError(
          `storagePaths["${first}"]: no such column. Use \`table.column\` or \`schema.table.column\` (database names) in \`schemas\`.`,
        );
      }
    },
  };
}

function prepareCatalog(
  snapshot: Snapshot,
  config: ResolvedConfig,
): ModelContext {
  const catalog = toCatalog(snapshot);
  const introspection = restrictSchemas(snapshot.generator, config.schemas);

  const tsType = (schema: string, format: string, typeSchema?: string) =>
    tsTypeOf(introspection, schema, format, typeSchema).replaceAll(
      /\(([\w.$]+)\)\[\]/g,
      "$1[]",
    );

  const enumsByName = new Map<string, readonly string[]>();

  for (const entry of catalog.enums) {
    enumsByName.set(`${entry.schema}.${entry.name}`, entry.values);
  }

  const jsonImports = new Map<string, JsonImport>();
  const unusedJson = new Set(Object.keys(config.json));

  // The `json` option of the Standard Schema generator names a schema value per
  // column; the column's type is that schema's output unless `json` says so.
  const standardSchemas = standardSchemaJson(config.generators);

  const standardSchemaTypeFor = (
    schema: string,
    table: string,
    column: string,
    named?: string,
  ): string | undefined => {
    const spec =
      named ??
      [`${schema}.${table}.${column}`, `${table}.${column}`]
        .map((candidate) => standardSchemas.get(candidate))
        .find((entry) => entry !== undefined);

    if (spec === undefined) {
      return undefined;
    }

    const [from, name] = spec.split("#");

    if (!from || !name) {
      throw new TypeError(
        `standardSchema({ json }) for ${table}.${column} must look like "./path.ts#schemaName"`,
      );
    }

    jsonImports.set(name, { name, from, value: true });

    return `StandardSchemaV1.InferOutput<typeof ${name}>`;
  };

  const jsonTypeFor = (
    schema: string,
    table: string,
    column: string,
  ): string | undefined => {
    const key = [`${schema}.${table}.${column}`, `${table}.${column}`].find(
      (candidate) => candidate in config.json,
    );

    const override = key === undefined ? undefined : config.json[key];

    if (key === undefined || !override) {
      return standardSchemaTypeFor(schema, table, column);
    }

    unusedJson.delete(key);

    if ("type" in override) {
      return override.type;
    }

    if ("import" in override) {
      const [from, name] = override.import.split("#");

      if (!from || !name) {
        throw new TypeError(
          `json["${key}"].import must look like "./path.ts#TypeName"`,
        );
      }

      jsonImports.set(name, { name, from });

      return name;
    }

    // A module reference gives both the JSON Schema and the type.
    return standardSchemaTypeFor(
      schema,
      table,
      column,
      moduleRefOf(override.schema),
    );
  };

  const optionsOf = (table: CatalogTable) =>
    configFor(config.tables, table.schema, table.name);

  const included = catalog.tables.filter(
    (table) =>
      config.schemas.includes(table.schema) && !optionsOf(table)?.exclude,
  );

  const keyOf = new Map<string, string>();
  const ownerOf = new Map<string, string>();

  for (const table of included) {
    const id = `${table.schema}.${table.name}`;
    const key = tableKey(table, config.casing, config.schemas);
    const other = ownerOf.get(key);

    if (other !== undefined) {
      throw new TypeError(
        `${other} and ${id} both generate the model key "${key}". Exclude one with \`tables["${id}"].exclude\`, or rename one of the tables.`,
      );
    }

    ownerOf.set(key, id);
    keyOf.set(id, key);
  }

  return {
    config,
    catalog,
    introspection,
    enumsByName,
    jsonImports,
    unusedJson,
    included,
    keyOf,
    warnings: [],
    notices: [],
    unmapped: [],
    domains: domainIndex(snapshot.extras.domains),
    tsType,
    jsonTypeFor,
    optionsOf,
  };
}

function draftTables(ctx: ModelContext): DraftTable[] {
  const { config, included, enumsByName, tsType, jsonTypeFor, optionsOf } = ctx;
  const storagePaths = storagePathsOf(config);
  const numbered = numberedColumnsOf(config);

  const tables = included.map((table) => {
    const casing = optionsOf(table)?.casing ?? config.casing;
    const checks = new Map<string, string[]>();
    const checkedNotNull = new Set<string>();

    for (const check of table.checks) {
      const union = parseCheckUnion(check.definition);

      if (union) {
        checks.set(union.column, union.values);
      }

      for (const column of parseCheckNotNull(check.definition)) {
        checkedNotNull.add(column);
      }
    }

    const fillers = table.triggers.filter(
      (trigger) =>
        trigger.timing === "before" &&
        trigger.level === "row" &&
        trigger.events.includes("insert"),
    );

    const insertOptional = new Set(optionsOf(table)?.insertOptional);
    const numberedColumns = numbered.get(`${table.schema}.${table.name}`);

    for (const name of insertOptional) {
      if (!table.columns.some((column) => column.name === name)) {
        throw new TypeError(
          `tables.${table.name}.insertOptional: "${name}" is not a column of ${table.schema}.${table.name}`,
        );
      }
    }

    const columns = table.columns.map((column): ColumnModel => {
      const enumValues = column.isEnum
        ? enumsByName.get(`${column.typeSchema}.${column.udt}`)
        : undefined;

      const values = enumValues ?? checks.get(column.name);

      const appColumn =
        table.schema === "public"
          ? config.appTables[table.name]?.columns?.[column.name]
          : undefined;

      // An encrypted column stores ciphertext as text; app code writes and
      // reveals its configured type.
      const sealed =
        appColumn?.encrypted === true
          ? APP_COLUMN_UDT[appColumn.type]
          : undefined;

      const udt = sealed ?? column.udt;
      const format = sealed ?? column.format;
      const json = isJsonUdt(udt);

      const override = json
        ? jsonTypeFor(table.schema, table.name, column.name)
        : undefined;

      const storage = storagePaths.lookup(
        table.schema,
        table.name,
        column.name,
        udt,
      );

      // Codec columns are read with a text cast, which turns an array into a
      // Postgres array literal (`{1,2}`) that no codec parses, so an array
      // column keeps its JSON type.
      const codec =
        override || values || storage || column.isArray
          ? undefined
          : codecFor(udt, config);

      const base =
        override ??
        (values
          ? enumType(values)
          : storage
            ? `StoragePath<${JSON.stringify(storage)}>`
            : codec
              ? CODEC_TYPE[codec]
              : undefined);

      const rawColumnType =
        base === undefined
          ? tsType(
              table.schema,
              format,
              sealed === undefined ? column.typeSchema : "pg_catalog",
            )
          : column.isArray
            ? arrayOf(base)
            : base;

      const readonly = column.generated || column.identity === "always";

      const resolved = columnResolution(
        column,
        table,
        ctx,
        values !== undefined,
      );

      const columnType =
        resolved.array &&
        resolved.elementNotNull === false &&
        rawColumnType.endsWith("[]")
          ? arrayOf(
              `${rawColumnType.slice(0, -2).replace(/^\((.*)\)$/s, "$1")} | null`,
            )
          : rawColumnType;

      const narrowed = column.nullable && checkedNotNull.has(column.name);
      const nullable = column.nullable && !narrowed && !resolved.notNull;

      const filled =
        column.hasDefault ||
        insertOptional.has(column.name) ||
        (numberedColumns?.has(column.name) ?? false) ||
        (narrowed &&
          fillers.some(
            (trigger) => trigger.fills?.includes(column.name) ?? true,
          ));

      // A view's computed columns are neither insertable nor updatable;
      // Postgres reports both through is_updatable.
      const insertable =
        !readonly &&
        table.insertable &&
        (table.kind !== "view" || column.updatable);

      const updatable = !readonly && table.updatable && column.updatable;

      const hidden =
        appColumn?.access === "server" || appColumn?.encrypted === true;

      return {
        ...(hidden ? { selectable: false as const } : {}),
        app: applyCasing(column.name, casing),
        db: column.name,
        snapshot: column,
        tsType: columnType,
        nullable,
        filled,
        optional: nullable || filled || readonly,
        readonly,
        values,
        json,
        codec,
        storage,
        insertable,
        updatable,
        resolved,
      };
    });

    const byApp = new Map<string, string>();

    for (const column of columns) {
      const other = byApp.get(column.app);

      if (other !== undefined) {
        throw new TypeError(
          `${table.schema}.${table.name}: columns "${other}" and "${column.db}" both become "${column.app}". Rename one, or set \`tables["${table.schema}.${table.name}"].casing: "snake"\`.`,
        );
      }

      byApp.set(column.app, column.db);
    }

    const byDb = new Map(columns.map((column) => [column.db, column]));

    return { table, casing, columns, byDb };
  });

  storagePaths.assertUsed();

  return tables;
}

/** Config entries that match no table or column. */
function configWarnings(ctx: ModelContext): string[] {
  const { config, catalog, unusedJson } = ctx;
  const schemasOf = new Map<string, string[]>();

  for (const table of catalog.tables) {
    if (!config.schemas.includes(table.schema)) {
      continue;
    }

    schemasOf.set(table.name, [
      ...(schemasOf.get(table.name) ?? []),
      table.schema,
    ]);
  }

  const known = (key: string): boolean => {
    const dot = key.indexOf(".");

    if (dot === -1) {
      return schemasOf.has(key);
    }

    return (
      schemasOf.get(key.slice(dot + 1))?.includes(key.slice(0, dot)) ?? false
    );
  };

  const warnings = [
    ...Object.keys(config.tables)
      .filter((name) => !known(name))
      .map(
        (name) =>
          `tables["${name}"]: no table by that name in ${config.schemas.join(", ")}, so the entry does nothing.`,
      ),
    ...Object.keys(config.tables).flatMap((name) => {
      const shared = (schemasOf.get(name) ?? [])
        .filter((schema) => !(`${schema}.${name}` in config.tables))
        .map((schema) => `${schema}.${name}`);

      return shared.length > 1
        ? [
            `tables["${name}"]: ${shared.join(" and ")} share the name, so the entry applies to each. Key it \`schema.table\` to pick one.`,
          ]
        : [];
    }),
    ...[...unusedJson].map(
      (key) =>
        `json["${key}"]: no json or jsonb column by that name, so the type is not used. Keys are \`table.column\` or \`schema.table.column\` with database names.`,
    ),
  ];

  return warnings;
}

function toTableModels(
  ctx: ModelContext,
  tables: readonly DraftTable[],
  relations: ReadonlyMap<string, RelationModel[]>,
): TableModel[] {
  const { config, keyOf, optionsOf } = ctx;
  const flagsConfig = config.extensions;
  const subjectDeletedAt = new Map<string, { db: string; source: string }>();
  const subjectTenant = new Map<string, string>();

  for (const [type, subject] of Object.entries(config.subjects)) {
    const table = subject.table.includes(".")
      ? subject.table
      : `public.${subject.table}`;

    // A block over the app's table names the app's tenant column here. The
    // tenant table itself (tenant on its id) is not scoped to one tenant.
    if (
      typeof subject.tenant === "string" &&
      subject.tenant !== (subject.id ?? "id")
    ) {
      subjectTenant.set(table, subject.tenant);
    }

    if (subject.deletedAt !== undefined) {
      subjectDeletedAt.set(table, {
        db: subject.deletedAt,
        source: `subjects.${type}.deletedAt`,
      });
    }
  }

  const tableModels: TableModel[] = tables.map(
    ({ table, casing, columns: drafted, byDb }) => {
      const id = `${table.schema}.${table.name}`;
      const renames = optionsOf(table)?.relations ?? {};
      const columnNames = new Set(drafted.map((column) => column.app));

      const list = dedupeRelations(
        relations.get(id) ?? [],
        columnNames,
        casing,
      ).map((relation) => ({
        ...relation,
        name: renames[relation.name] ?? relation.name,
      }));

      const has = (db: string): string | undefined => byDb.get(db)?.app;

      const flags: {
        softDelete?: string;
        timestamps?: { createdAt?: string; updatedAt?: string };
        tenant?: string;
        actor?: {
          createdBy?: string;
          updatedBy?: string;
          impersonatedBy?: string;
        };
      } = {};

      const subjectColumn = subjectDeletedAt.get(id);

      const softDelete =
        subjectColumn !== undefined && byDb.has(subjectColumn.db)
          ? subjectColumn
          : flagsConfig.softDelete
            ? {
                db: flagsConfig.softDelete.column,
                source: "blocks.trash.options.deletedAt",
              }
            : undefined;

      const softDeleteColumn = softDelete && byDb.get(softDelete.db);

      if (softDelete && softDeleteColumn) {
        const udt = softDeleteColumn.snapshot.udt;

        if (softDeleteColumn.snapshot.isArray || !SOFT_DELETE_UDTS.has(udt)) {
          throw new TypeError(
            `${softDelete.source}: ${id}.${softDelete.db} is ${udt}, but the trash extension writes a timestamp. Use timestamptz or timestamp.`,
          );
        }

        flags.softDelete = softDeleteColumn.app;
      }

      if (flagsConfig.timestamps) {
        const createdAt = has(flagsConfig.timestamps.createdAt);
        const updatedAt = has(flagsConfig.timestamps.updatedAt);

        if (createdAt || updatedAt) {
          flags.timestamps = {
            ...(createdAt ? { createdAt } : {}),
            ...(updatedAt ? { updatedAt } : {}),
          };
        }
      }

      if (flagsConfig.tenant) {
        const mapped = subjectTenant.get(id);

        const column =
          (mapped === undefined ? undefined : has(mapped)) ??
          has(flagsConfig.tenant.column);

        if (column) {
          flags.tenant = column;
        }
      }

      if (flagsConfig.actor) {
        const createdBy = has(flagsConfig.actor.createdBy);
        const updatedBy = has(flagsConfig.actor.updatedBy);
        const impersonatedBy = has(flagsConfig.actor.impersonatedBy);

        if (createdBy || updatedBy || impersonatedBy) {
          flags.actor = {
            ...(createdBy ? { createdBy } : {}),
            ...(updatedBy ? { updatedBy } : {}),
            ...(impersonatedBy ? { impersonatedBy } : {}),
          };
        }
      }

      const columns = fillerOptional(drafted, flags);
      const key = keyOf.get(id) ?? table.name;
      const columnMeta: Record<string, ColumnMeta> = {};

      for (const column of columns) {
        const meta: {
          -readonly [K in keyof ColumnMeta]: ColumnMeta[K];
        } = { db: column.db, type: column.resolved.type };

        if (column.nullable) {
          meta.nullable = true;
        }

        if (column.filled) {
          meta.hasDefault = true;
        }

        if (column.readonly) {
          meta.generated = true;
        }

        if (column.snapshot.identity) {
          meta.identity = column.snapshot.identity;
        }

        if (!column.readonly && !column.insertable) {
          meta.insertable = false;
        }

        if (!column.readonly && !column.updatable) {
          meta.updatable = false;
        }

        if (column.selectable === false) {
          meta.selectable = false;
        }

        if (column.resolved.array) {
          meta.array = true;
        }

        if (column.resolved.elementNotNull !== undefined) {
          meta.elementNotNull = column.resolved.elementNotNull;
        }

        if (column.resolved.elementBounds !== undefined) {
          meta.elementBounds = column.resolved.elementBounds;
        }

        if (
          column.json ||
          column.resolved.type === "json" ||
          column.resolved.type === "jsonb"
        ) {
          meta.json = true;
        }

        if (column.resolved.fields) {
          meta.fields = column.resolved.fields;
        }

        if (column.resolved.bounds) {
          Object.assign(meta, column.resolved.bounds);
        }

        if (column.values) {
          meta.enum = column.values;
        }

        if (column.codec) {
          meta.codec = column.codec;
        }

        if (column.storage) {
          meta.storage = column.storage;
        }

        if (
          config.sensitive.includes(`${table.name}.${column.db}`) ||
          config.sensitive.includes(
            `${table.schema}.${table.name}.${column.db}`,
          )
        ) {
          meta.sensitive = true;
        }

        const columnComment = commentMeta(column.snapshot.comment);

        if (config.gen.descriptions === false) {
          if (columnComment.deprecated) {
            meta.deprecated = true;
          }
        } else {
          Object.assign(meta, columnComment);
        }

        columnMeta[column.app] = meta;
      }

      const app = (db: string): string => byDb.get(db)?.app ?? db;
      const uniqueKeys: Record<string, readonly string[]> = {};

      for (const unique of table.uniques) {
        uniqueKeys[unique.name] = unique.columns.map(app);
      }

      const relationMeta: Record<string, RelationMeta> = {};

      for (const relation of list) {
        relationMeta[relation.name] = relation.meta;
      }

      const shares = declaredTableShares(config);

      const share = (
        shares[`${table.schema}.${table.name}`] ?? shares[table.name]
      )?.share;

      return {
        key,
        snapshot: table,
        casing,
        columns,
        relations: list,
        meta: {
          key,
          name: table.name,
          schema: table.schema,
          kind: table.kind,
          columns: columnMeta,
          primaryKey: table.primaryKey.map(app),
          uniqueKeys,
          relations: relationMeta,
          flags,
          ...(config.gen.descriptions === false
            ? commentMeta(table.comment).deprecated
              ? { deprecated: true as const }
              : {}
            : commentMeta(table.comment)),
          ...(share
            ? {
                share: {
                  kind: share.share,
                  permissions: [...share.permissions].toSorted(),
                },
              }
            : {}),
        },
      };
    },
  );

  return tableModels;
}

/**
 * The columns a repository extension fills (`timestamps`, `actor`,
 * `softDelete`) are optional on Insert for tables and views alike. The
 * extension refuses a value for them unless the call passes `{ override: true
 * }`, so a required column would be one no call could set. The installed blocks
 * decide this, not the column's default: a view reports none, and under `stamp:
 * "trigger"` the trigger fills the column instead of the client.
 */
function fillerOptional(
  columns: readonly ColumnModel[],
  flags: {
    readonly softDelete?: string;
    readonly timestamps?: Readonly<Record<string, string>>;
    readonly actor?: Readonly<Record<string, string>>;
  },
): readonly ColumnModel[] {
  const filled = new Set([
    ...Object.values(flags.timestamps ?? {}),
    ...Object.values(flags.actor ?? {}),
    ...(flags.softDelete === undefined ? [] : [flags.softDelete]),
  ]);

  return columns.map((column) =>
    filled.has(column.app) && column.insertable && !column.optional
      ? { ...column, filled: true, optional: true }
      : column,
  );
}

function buildEnums(ctx: ModelContext): EnumModel[] {
  const { config, catalog } = ctx;

  const includedEnums = catalog.enums.filter((entry) =>
    config.schemas.includes(entry.schema),
  );

  const enumNameCount = new Map<string, number>();

  for (const entry of includedEnums) {
    enumNameCount.set(entry.name, (enumNameCount.get(entry.name) ?? 0) + 1);
  }

  const enums: EnumModel[] = includedEnums.map((entry) => {
    const key =
      entry.schema !== "public" && (enumNameCount.get(entry.name) ?? 0) > 1
        ? `${entry.schema}_${entry.name}`
        : entry.name;

    return {
      schema: entry.schema,
      name: entry.name,
      key,
      constant: identifier(`${toCamel(key)}Values`),
      typeName: identifier(pascal(key)),
      values: entry.values,
    };
  });

  return enums;
}

function assembleMeta(
  config: ResolvedConfig,
  tableModels: readonly TableModel[],
  enums: readonly EnumModel[],
  functions: readonly FunctionModel[],
  functionSources: Readonly<Record<string, string>> | undefined,
): SchemaMeta {
  const tablesMeta: Record<string, TableMeta> = {};

  for (const table of tableModels) {
    tablesMeta[table.key] = table.meta;
  }

  const enumsMeta: Record<string, readonly string[]> = {};

  for (const entry of enums) {
    enumsMeta[entry.key] = entry.values;
  }

  const functionsMeta: Record<string, FunctionMeta> = {};

  for (const [key, group] of functionGroups(functions)) {
    const [first] = group;

    if (!first) {
      continue;
    }

    functionsMeta[key] =
      group.length === 1
        ? first.meta
        : { ...first.meta, overloads: group.map(signatureOf) };
  }

  const claimOverrides: Partial<Record<keyof ClaimsMeta, string>> = {};

  // SAFETY: DEFAULT_CLAIMS has one entry per configurable ClaimsMeta key, and
  // Object.keys widens the keys to string. Truncation markers are separate.
  for (const key of Object.keys(DEFAULT_CLAIMS) as Exclude<
    keyof ClaimsMeta,
    "permissionsTruncated" | "teamIdsTruncated"
  >[]) {
    if (config.claims[key] !== DEFAULT_CLAIMS[key]) {
      claimOverrides[key] = config.claims[key];
    }
  }

  Object.assign(claimOverrides, claimMarkerOverrides(config));

  const tenantClaim =
    config.claims.tenant === DEFAULT_CLAIMS.tenant
      ? undefined
      : tenantClaimPaths(config.claims.tenant);

  const meta: SchemaMeta = {
    version: 1,
    casing: config.casing,
    tables: tablesMeta,
    enums: enumsMeta,
    functions: functionsMeta,
    ...(Object.keys(config.buckets).length > 0
      ? {
          buckets: Object.fromEntries(
            Object.entries(config.buckets).map(([name, bucket]) => [
              name,
              {
                id:
                  bucket.id ??
                  name.replaceAll(/[A-Z]/g, (char) => `-${char.toLowerCase()}`),
                public: bucket.public ?? false,
                path: bucket.path,
                ...(bucket.policy
                  ? {
                      policy:
                        typeof bucket.policy === "string"
                          ? bucket.policy
                          : resolveProviderSql(
                              `buckets.${name}`,
                              bucket.policy,
                              config.authorization?.functions,
                            ),
                    }
                  : {}),
                ...(bucket.policy === "tenant" && tenantClaim
                  ? { tenant: { claim: tenantClaim } }
                  : {}),
                ...(bucket.fileSizeLimit
                  ? { fileSizeLimit: bucket.fileSizeLimit }
                  : {}),
                ...(bucket.allowedMimeTypes
                  ? { allowedMimeTypes: bucket.allowedMimeTypes }
                  : {}),
                ...(bucket.versioning ? { versioning: true } : {}),
                ...(bucket.lifecycle ? { lifecycle: bucket.lifecycle } : {}),
              },
            ]),
          ),
        }
      : {}),
    ...(Object.keys(config.topics).length > 0 ? { topics: config.topics } : {}),
    ...(config.realtime.tables.length > 0
      ? {
          realtime: realtimeMeta(
            config.realtime.tables,
            config.realtime.users,
            tableModels,
          ),
        }
      : {}),
    ...(Object.keys(claimOverrides).length > 0
      ? { claims: claimOverrides }
      : {}),
    ...bootstrapMeta(config, functionSources, tableModels),
    ...functionSharesMeta(config, tableModels),
  };

  return meta;
}

/** Builds the codegen model from a snapshot and config. */
export function buildModel(snapshot: Snapshot, config: ResolvedConfig): Model {
  const ctx = prepareCatalog(snapshot, config);
  const tables = draftTables(ctx);

  recordUnmapped(ctx.unmapped, ctx.notices);

  ctx.warnings.push(...configWarnings(ctx));
  const relations = buildRelations(ctx, tables);
  const tableModels = toTableModels(ctx, tables, relations);
  const enums = buildEnums(ctx);
  const functions = buildFunctions(ctx, tableModels);

  return {
    tables: tableModels,
    enums,
    functions,
    jsonImports: [...ctx.jsonImports.values()],
    meta: assembleMeta(
      config,
      tableModels,
      enums,
      functions,
      snapshot.extras.functionSources,
    ),
    config,
    catalog: ctx.catalog,
    introspection: ctx.introspection,
    warnings: ctx.warnings,
    notices: ctx.notices,
  };
}

function deepFreeze<T>(value: T): T {
  if (typeof value === "object" && value !== null && !Object.isFrozen(value)) {
    Object.freeze(value);

    for (const entry of Object.values(value)) {
      deepFreeze(entry);
    }
  }

  return value;
}

/**
 * The public, frozen view of the model that generators receive, with the
 * installed blocks `generatorBlocks` lists.
 */
export function generatorModel(
  model: Model,
  blocks: readonly GeneratorBlock[] = [],
): GeneratorModel {
  return deepFreeze({
    tables: model.tables.map((table) => ({
      key: table.key,
      schema: table.snapshot.schema,
      name: table.snapshot.name,
      casing: table.casing,
      columns: table.columns.map((column) => ({
        app: column.app,
        db: column.db,
        tsType: column.tsType,
        nullable: column.nullable,
        optional: column.optional,
        readonly: column.readonly,
        values: column.values === undefined ? undefined : [...column.values],
        json: column.json,
      })),
    })),
    enums: model.enums.map((entry) => ({
      schema: entry.schema,
      name: entry.name,
      values: [...entry.values],
    })),
    functions: model.functions.map((fn) => ({
      key: fn.key,
      schema: fn.meta.schema,
      args: fn.args.map((arg) => ({
        name: arg.name,
        tsType: arg.tsType,
        optional: arg.optional,
        values: arg.values === undefined ? undefined : [...arg.values],
      })),
      returns: fn.returns,
      returnsSet: fn.meta.returnsSet,
      volatility: fn.meta.volatility,
      ...(fn.returnsFields
        ? { returnsFields: columnFields(fn.returnsFields) }
        : {}),
    })),
    blocks,
  });
}

/**
 * Makes relation names unique per table and distinct from column names: two FKs
 * to the same table become `customersByPrimaryContact`-style names. A composite
 * key that shares its first column with a single-column key to the same table
 * is an alias of that relation, not a second name. When names still collide,
 * they use every column of the key, then the constraint name, and only then a
 * trailing `_`.
 */
function dedupeRelations(
  list: readonly RelationModel[],
  columns: ReadonlySet<string>,
  casing: Casing,
): RelationModel[] {
  const collapsed = collapseCompositeAliases(list);

  const suffixed = (relation: RelationModel, suffix: string): string =>
    applyCasing(`${relation.base}_by_${suffix}`, casing);

  const keyColumns = (relation: RelationModel, all: boolean): string =>
    (all
      ? relation.fkColumns
      : namingColumns(relation.fkColumns, relation.refColumns)
    )
      .map((column) => column.replace(/_?[iI]d$/, ""))
      .join("_");

  const repeated = (names: readonly string[]): Set<string> => {
    const seen = new Set<string>();
    const twice = new Set<string>();

    for (const name of names) {
      (seen.has(name) ? twice : seen).add(name);
    }

    return twice;
  };

  const plain = repeated(collapsed.map((relation) => relation.name));

  const steps = [
    (relation: RelationModel) => suffixed(relation, keyColumns(relation, true)),
    (relation: RelationModel) => suffixed(relation, relation.meta.foreignKey),
  ];

  const names = steps.reduce(
    (current, step) => {
      const clash = repeated(current);

      return collapsed.map((relation, index) => {
        const name = current[index] ?? relation.name;

        return clash.has(name) || columns.has(name) ? step(relation) : name;
      });
    },
    collapsed.map((relation) =>
      plain.has(relation.name) || columns.has(relation.name)
        ? suffixed(relation, keyColumns(relation, false))
        : relation.name,
    ),
  );

  const used = new Set<string>();

  return collapsed.map((relation, index) => {
    let name = names[index] ?? relation.name;

    while (used.has(name) || columns.has(name)) {
      name = `${name}_`;
    }

    used.add(name);

    return { ...relation, name };
  });
}

function realtimeMeta(
  names: readonly string[],
  users: Readonly<Record<string, string>>,
  tables: readonly TableModel[],
): Record<string, RealtimeTableMeta> {
  const out: Record<string, RealtimeTableMeta> = {};

  for (const name of names) {
    const table = tables.find(
      (candidate) =>
        candidate.meta.name === name ||
        `${candidate.meta.schema}.${candidate.meta.name}` === name,
    );

    if (!table) {
      throw new CliError(
        "config_invalid",
        `database.realtime.tables: unknown table "${name}". Check the name and \`schemas\`.`,
      );
    }

    const owner = users[name];

    if (owner !== undefined) {
      const user = Object.entries(table.meta.columns).find(
        ([, column]) => column.db === owner,
      )?.[0];

      if (user === undefined) {
        throw new CliError(
          "config_invalid",
          `database.realtime.users: "${name}" has no column "${owner}".`,
        );
      }

      out[table.key] = { user };
      continue;
    }

    const tenant = table.meta.flags.tenant;
    out[table.key] = tenant ? { tenant } : {};
  }

  return out;
}
