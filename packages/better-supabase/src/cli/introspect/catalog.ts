import type {
  GeneratorMetadata,
  PostgresColumn,
  PostgresFunction,
} from "./typegen.ts";
import type {
  Catalog,
  CatalogColumn,
  CatalogEnum,
  CatalogForeignKey,
  CatalogFunction,
  CatalogTable,
  ExtrasTable,
  Snapshot,
} from "./types.ts";

import { byCodePoint } from "../compare.ts";
import { baseTypeOf, domainIndex } from "./domains.ts";

const byName = (a: { schema: string; name: string }, b: typeof a): number =>
  a.schema === b.schema
    ? a.name < b.name
      ? -1
      : a.name > b.name
        ? 1
        : 0
    : a.schema < b.schema
      ? -1
      : 1;

function toColumn(column: PostgresColumn): CatalogColumn {
  const isArray = column.data_type === "ARRAY";
  const udt = isArray ? column.format.replace(/^_/, "") : column.format;

  const defaultValue =
    column.default_value === null || column.default_value === undefined
      ? null
      : String(column.default_value);

  return {
    name: column.name,
    udt,
    format: column.format,
    typeSchema: column.type_schema,
    isArray,
    isEnum: column.enums.length > 0,
    ...(column.domain ? { domain: column.domain } : {}),
    nullable: column.is_nullable,
    hasDefault:
      (column.has_default ?? defaultValue !== null) ||
      column.identity_generation !== null ||
      column.is_generated,
    default: defaultValue,
    identity:
      column.identity_generation === "ALWAYS"
        ? "always"
        : column.identity_generation === "BY DEFAULT"
          ? "by default"
          : null,
    generated: column.is_generated,
    updatable: column.is_updatable,
    comment: column.comment,
  };
}

interface FunctionType {
  readonly name: string;
  readonly schema: string;
  /** A NOT NULL domain, resolved to its base type. */
  readonly notNull?: boolean;
}

function toFunction(
  fn: PostgresFunction,
  typeOf: (id: number) => FunctionType | undefined,
  relationName: (id: number | null) => string | null,
): CatalogFunction {
  const args: CatalogFunction["args"][number][] = [];
  const table: NonNullable<CatalogFunction["returnsTable"]>[number][] = [];

  for (const [index, arg] of fn.args.entries()) {
    const type = typeOf(arg.type_id);
    const raw = type?.name ?? "unknown";
    const typeSchema = type ? { typeSchema: type.schema } : {};
    const name = arg.name || `arg${index + 1}`;

    if (arg.mode === "in" || arg.mode === "inout" || arg.mode === "variadic") {
      const isArray = raw.startsWith("_");
      args.push({
        name,
        udt: isArray ? raw.slice(1) : raw,
        ...typeSchema,
        isArray,
        hasDefault: arg.has_default === true,
      });
    }

    if (arg.mode === "table" || arg.mode === "out" || arg.mode === "inout") {
      table.push({
        name,
        udt: raw,
        ...typeSchema,
        ...(type?.notNull || arg.is_nullable === false
          ? { notNull: true as const }
          : {}),
      });
    }
  }

  const returnType = typeOf(fn.return_type_id);
  const searchPath = fn.config_params?.["search_path"];

  return {
    schema: fn.schema,
    name: fn.name,
    signature: fn.identity_argument_types,
    args,
    returnsTable: fn.args.some((arg) => arg.mode === "table") ? table : null,
    returns: returnType?.name ?? fn.return_type,
    ...(returnType ? { returnsSchema: returnType.schema } : {}),
    returnsRelation: relationName(fn.return_type_relation_id),
    returnsSet: fn.is_set_returning_function,
    // SAFETY: typegen reports behavior as IMMUTABLE, STABLE or VOLATILE, so the
    // lower-cased value is a volatility.
    volatility: fn.behavior.toLowerCase() as CatalogFunction["volatility"],
    securityDefiner: fn.security_definer,
    language: fn.language,
    searchPath:
      searchPath === undefined ? null : searchPath.replace(/^""$/, ""),
  };
}

/** Joins the typegen metadata and the extras into one record per object. */
export function toCatalog(snapshot: Snapshot): Catalog {
  const meta: GeneratorMetadata = snapshot.generator;

  const extras = new Map<number, ExtrasTable>(
    snapshot.extras.tables.map((table) => [table.id, table]),
  );

  const columns = new Map<number, PostgresColumn[]>();

  for (const column of meta.columns) {
    const list = columns.get(column.table_id);

    if (list) {
      list.push(column);
    } else {
      columns.set(column.table_id, [column]);
    }
  }

  const primaryKeys = new Map<number, string[]>();

  for (const key of meta.primaryKeys) {
    const list = primaryKeys.get(key.table_id);

    if (list) {
      list.push(key.name);
    } else {
      primaryKeys.set(key.table_id, [key.name]);
    }
  }

  const relationNames = new Map<number, string>();

  for (const list of [
    meta.tables,
    meta.foreignTables,
    meta.views,
    meta.materializedViews,
  ]) {
    for (const entry of list) {
      relationNames.set(entry.id, `${entry.schema}.${entry.name}`);
    }
  }

  // PostgREST also lists a foreign key once per view over the referenced
  // table, under the same constraint name. Only the table it references is
  // the key's target; the view entries would add relations (and rename the
  // real one to tell them apart) on every table that references it.
  const viewNames = new Set(
    [...meta.views, ...meta.materializedViews].map(
      (view) => `${view.schema}.${view.name}`,
    ),
  );

  const viewComments = snapshot.extras.viewColumnComments ?? {};

  const relationships = Map.groupBy(
    meta.relationships,
    (rel) => `${rel.schema}.${rel.relation}`,
  );

  const foreignKeysOf = (
    schema: string,
    name: string,
    extra: ExtrasTable | undefined,
  ): CatalogForeignKey[] => {
    const actions = new Map(
      (extra?.foreignKeys ?? []).map((fk) => [fk.name, fk]),
    );

    return (relationships.get(`${schema}.${name}`) ?? [])
      .filter(
        (rel) =>
          rel.schema === schema &&
          rel.relation === name &&
          actions.has(rel.foreign_key_name) &&
          !viewNames.has(`${rel.referenced_schema}.${rel.referenced_relation}`),
      )
      .map((rel) => {
        const action = actions.get(rel.foreign_key_name);

        return {
          name: rel.foreign_key_name,
          columns: rel.columns,
          refSchema: rel.referenced_schema,
          refTable: rel.referenced_relation,
          refColumns: rel.referenced_columns,
          oneToOne: rel.is_one_to_one,
          onDelete: action?.onDelete ?? "no action",
          onUpdate: action?.onUpdate ?? "no action",
          ...(action?.deferrable ? { deferrable: true as const } : {}),
          ...(action?.initiallyDeferred
            ? { initiallyDeferred: true as const }
            : {}),
          ...(action?.match ? { match: action.match } : {}),
        };
      })
      .toSorted((a, b) => byCodePoint(a.name, b.name));
  };

  const build = (
    entry: { id: number; schema: string; name: string; comment: string | null },
    flags: Pick<
      CatalogTable,
      | "kind"
      | "rls"
      | "forceRls"
      | "replicaIdentity"
      | "insertable"
      | "updatable"
    >,
  ): CatalogTable => {
    const extra = extras.get(entry.id);

    const own = [...(columns.get(entry.id) ?? [])].toSorted(
      (a, b) => a.ordinal_position - b.ordinal_position,
    );

    return {
      id: entry.id,
      schema: entry.schema,
      name: entry.name,
      comment: entry.comment,
      ...flags,
      columns: own.map((column) => {
        const entryColumn = toColumn(column);

        const viewComment =
          viewComments[`${entry.schema}.${entry.name}`]?.[column.name];

        return entryColumn.comment === null && viewComment !== undefined
          ? { ...entryColumn, comment: viewComment }
          : entryColumn;
      }),
      primaryKey:
        extra && extra.primaryKey.length > 0
          ? extra.primaryKey
          : (primaryKeys.get(entry.id) ?? []),
      uniques: extra?.uniques ?? [],
      foreignKeys: foreignKeysOf(entry.schema, entry.name, extra),
      checks: extra?.checks ?? [],
      indexes: extra?.indexes ?? [],
      policies: extra?.policies ?? [],
      triggers: extra?.triggers ?? [],
      grants: extra?.grants ?? [],
      ...(extra?.columnGrants ? { columnGrants: extra.columnGrants } : {}),
      ...(extra?.partitionOf ? { partitionOf: extra.partitionOf } : {}),
    };
  };

  const tables: CatalogTable[] = [
    ...meta.tables.map((table) =>
      build(table, {
        kind: "table",
        rls: table.rls_enabled,
        forceRls: table.rls_forced,
        replicaIdentity: table.replica_identity,
        insertable: true,
        updatable: true,
      }),
    ),
    ...meta.foreignTables.map((table) =>
      build(table, {
        kind: "table",
        rls: false,
        forceRls: false,
        replicaIdentity: null,
        insertable: true,
        updatable: true,
      }),
    ),
    ...meta.views.map((view) =>
      build(view, {
        kind: "view",
        rls: false,
        forceRls: false,
        replicaIdentity: null,
        insertable: view.is_insert_enabled ?? view.is_updatable,
        updatable: view.is_update_enabled ?? view.is_updatable,
      }),
    ),
    ...meta.materializedViews.map((view) =>
      build(view, {
        kind: "view",
        rls: false,
        forceRls: false,
        replicaIdentity: null,
        insertable: false,
        updatable: false,
      }),
    ),
  ].toSorted(byName);

  const included = new Set(snapshot.schemas);

  const enums: CatalogEnum[] = meta.types
    .filter((type) => type.enums.length > 0 && included.has(type.schema))
    .map((type) => ({
      schema: type.schema,
      name: type.name,
      values: type.enums,
    }))
    .toSorted(byName);

  const types = new Map(meta.types.map((type) => [type.id, type]));

  const comments = snapshot.extras.functionComments ?? {};

  const domains = domainIndex(snapshot.extras.domains);

  const functionType = (id: number): FunctionType | undefined => {
    const type = types.get(id);

    if (type === undefined) {
      return undefined;
    }

    const { name, schema } = baseTypeOf(meta.types, type);

    return {
      name,
      schema,
      notNull: domains.get(`${type.schema}.${type.name}`)?.notNull ?? false,
    };
  };

  const functions = meta.functions
    .map((fn) => {
      const entry = toFunction(fn, functionType, (id) =>
        id === null ? null : (relationNames.get(id) ?? null),
      );

      const comment =
        comments[`${fn.schema}.${fn.name}(${fn.identity_argument_types})`];

      return comment === undefined ? entry : { ...entry, comment };
    })
    .toSorted((a, b) => byName(a, b) || byCodePoint(a.signature, b.signature));

  return {
    schemas: snapshot.schemas,
    tables,
    enums,
    functions,
    buckets: snapshot.extras.buckets,
    realtime: snapshot.extras.realtime,
  };
}
