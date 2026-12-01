/**
 * The only module that imports `@supabase/postgrest-typegen`. It is alpha, so
 * every use goes through here. It is an optional peer that accepts a range of
 * releases; the CLI is tested against `TYPEGEN_VERSION` and prints a notice for
 * any other. Without it, the functions here throw an install message.
 */
import type * as Generation from "@supabase/postgrest-typegen/generation";
import type * as Oxfmt from "oxfmt";

import { fileURLToPath } from "node:url";

import type { GeneratorMetadata } from "../../config/index.ts";

import { byCodePoint } from "../compare.ts";
import { errorText } from "../core/errors.ts";
import { versionAt } from "../peers.ts";
import { TYPEGEN_VERSION } from "./typegen-version.ts";

const TYPEGEN = "@supabase/postgrest-typegen";

/** Why a command that reads or generates schema types stops without the peer. */
export const TYPEGEN_MISSING: string = `better-supabase needs the "${TYPEGEN}" package to read your schema and generate types. Install it: pnpm add -D ${TYPEGEN}@${TYPEGEN_VERSION}`;

/** Thrown by every function here when the optional peer is not installed. */
export class TypegenMissingError extends Error {
  constructor() {
    super(TYPEGEN_MISSING);
    this.name = "TypegenMissingError";
  }
}

const missing = (): never => {
  throw new TypegenMissingError();
};

/**
 * `/generation` is light and its functions are synchronous (`buildModel` calls
 * `tsTypeOf`), so it loads with this module, which the commands that need it
 * import on demand. The package root and `/introspection` build their arktype
 * schemas on import (about 90 ms), so they load when a command reads or
 * validates metadata, not for `--help`.
 */
const generation: typeof Generation | undefined =
  await import("@supabase/postgrest-typegen/generation").catch(() => undefined);

const getGeneration = (): typeof Generation => generation ?? missing();

/** The installed postgrest-typegen release, `undefined` when it is missing. */
export async function typegenVersion(): Promise<string | undefined> {
  if (generation === undefined) {
    return undefined;
  }

  return versionAt(fileURLToPath(import.meta.resolve(`${TYPEGEN}/generation`)));
}

/**
 * Notice for a postgrest-typegen release other than the one this CLI is tested
 * against.
 */
export function typegenVersionNotice(
  installed: string | undefined,
): string | undefined {
  if (installed === undefined || installed === TYPEGEN_VERSION) {
    return undefined;
  }

  return `Notice: ${TYPEGEN}@${installed} is installed; this better-supabase release is tested against ${TYPEGEN_VERSION}. database.types.ts can differ from \`supabase gen types\` output until both use the same release. Pin it: pnpm add -D ${TYPEGEN}@${TYPEGEN_VERSION}`;
}

const metadataModule = () =>
  import("@supabase/postgrest-typegen").catch(missing);

const introspectionModule = () =>
  import("@supabase/postgrest-typegen/introspection").catch(missing);

export type {
  GeneratorMetadata,
  PostgresColumn,
  PostgresFunction,
} from "../../config/index.ts";

/**
 * A connection `introspect()` reads the catalog through, as postgrest-typegen
 * types it.
 */
export interface Queryable {
  // oxlint-disable-next-line typescript/no-explicit-any -- matches postgrest-typegen's own signature.
  query(sql: string): Promise<{ rows: any[] }>;
}

/** Introspects `schemas`, keeping only the types they reference. */
export async function getGeneratorMetadata(
  db: Queryable,
  schemas: readonly string[],
): Promise<GeneratorMetadata> {
  const [metadata, positions] = await Promise.all([
    introspectionModule().then(({ introspect }) =>
      introspect(db, { includedSchemas: [...schemas] }),
    ),
    db.query(argumentPositionsSql(schemas)),
  ]);

  return pruneTypes(orderArgsByPosition(metadata, positions.rows), schemas);
}

/** One function's argument types and names in declaration order, from `pg_proc`. */
export interface ArgumentPositions {
  readonly id: number | string;
  readonly types: readonly (number | string)[] | null;
  readonly names: readonly string[] | null;
}

const sqlLiteral = (value: string): string =>
  `'${value.replaceAll("'", "''")}'`;

/**
 * The argument order postgrest-typegen loses: its catalog query aggregates the
 * arguments without an order, so two unnamed arguments (pgvector's operators,
 * citext casts) swap places between database resets. Workaround for
 * supabase/sdk#382: remove this query and `orderArgsByPosition` once the pinned
 * postgrest-typegen orders the arguments itself.
 */
function argumentPositionsSql(schemas: readonly string[]): string {
  return `select p.oid::int8 as id,
  coalesce(p.proallargtypes, p.proargtypes::oid[])::int8[] as types,
  p.proargnames as names
from pg_catalog.pg_proc p
join pg_catalog.pg_namespace n on n.oid = p.pronamespace
where p.prokind = 'f'
  and n.nspname = any (array[${schemas.map(sqlLiteral).join(", ") || "''"}]::text[])`;
}

/**
 * `rpcFunctions` is derived from `functions`, so it goes stale when they are
 * reordered, renumbered or filtered. Generators resolve it again when it is
 * absent. Workaround for TODO(upstream-link: typegen-rpc-functions): remove
 * once postgrest-typegen derives `rpcFunctions` when it generates, not when it
 * introspects.
 */
function withoutRpcFunctions({
  rpcFunctions: _derived,
  ...metadata
}: GeneratorMetadata): GeneratorMetadata {
  return metadata;
}

/**
 * Puts every function's arguments back in declaration order, so the sort by
 * name that follows (stable) keeps unnamed arguments by position.
 */
export function orderArgsByPosition(
  metadata: GeneratorMetadata,
  rows: readonly ArgumentPositions[],
): GeneratorMetadata {
  const byId = new Map(rows.map((row) => [Number(row.id), row]));

  return {
    ...withoutRpcFunctions(metadata),
    functions: metadata.functions.map((fn) => {
      const row = byId.get(fn.id);

      if (!row?.types || fn.args.length < 2) {
        return fn;
      }

      const pending = [...fn.args];
      const ordered: (typeof fn.args)[number][] = [];

      for (const [index, type] of row.types.entries()) {
        const name = row.names?.[index] ?? "";

        const at = pending.findIndex(
          (arg) => arg.type_id === Number(type) && arg.name === name,
        );

        if (at !== -1) {
          ordered.push(...pending.splice(at, 1));
        }
      }

      return { ...fn, args: [...ordered, ...pending] };
    }),
  };
}

/** Postgres assigns oids below this to built-in objects; those are stable. */
const FIRST_NORMAL_OID = 16_384;

/**
 * Replaces the oids of user objects with ids derived from their names and
 * zeroes size estimates, so a snapshot of the same schema is byte-identical
 * after `supabase db reset` or on another machine. Returns the id mapping for
 * data keyed by the old oids. Workaround for supabase/sdk#385: use the upstream
 * option once postgrest-typegen can emit stable ids.
 */
export function stabilizeMetadata(metadata: GeneratorMetadata): {
  metadata: GeneratorMetadata;
  ids: ReadonlyMap<number, number>;
} {
  const ids = new Map<number, number>();

  const assign = (
    base: number,
    entries: readonly { id: number; key: string }[],
  ): void => {
    const sorted = entries.toSorted((a, b) => byCodePoint(a.key, b.key));

    for (const [index, entry] of sorted.entries()) {
      if (entry.id >= FIRST_NORMAL_OID) {
        ids.set(entry.id, base + index);
      }
    }
  };

  assign(
    1_000_000,
    [
      ...metadata.tables,
      ...metadata.foreignTables,
      ...metadata.views,
      ...metadata.materializedViews,
    ].map((entry) => ({ id: entry.id, key: `${entry.schema}.${entry.name}` })),
  );
  assign(
    2_000_000,
    metadata.types.map((entry) => ({
      id: entry.id,
      key: `${entry.schema}.${entry.name}`,
    })),
  );
  assign(
    3_000_000,
    metadata.functions.map((entry) => ({
      id: entry.id,
      key: `${entry.schema}.${entry.name}(${entry.identity_argument_types})`,
    })),
  );
  assign(
    4_000_000,
    metadata.schemas.map((entry) => ({ id: entry.id, key: entry.name })),
  );
  const map = (id: number): number => ids.get(id) ?? id;

  const mapNullable = (id: number | null): number | null =>
    id === null ? null : map(id);

  const stable: GeneratorMetadata = {
    ...withoutRpcFunctions(metadata),
    schemas: metadata.schemas.map((entry) => ({ ...entry, id: map(entry.id) })),
    tables: metadata.tables.map((entry) => ({
      ...entry,
      id: map(entry.id),
      bytes: 0,
      size: "0 bytes",
      live_rows_estimate: 0,
      dead_rows_estimate: 0,
    })),
    foreignTables: metadata.foreignTables.map((entry) => ({
      ...entry,
      id: map(entry.id),
    })),
    views: metadata.views.map((entry) => ({ ...entry, id: map(entry.id) })),
    materializedViews: metadata.materializedViews.map((entry) => ({
      ...entry,
      id: map(entry.id),
    })),
    columns: metadata.columns.map((entry) => ({
      ...entry,
      table_id: map(entry.table_id),
      id: `${map(entry.table_id)}.${entry.ordinal_position}`,
    })),
    primaryKeys: metadata.primaryKeys.map((entry) => ({
      ...entry,
      table_id: map(entry.table_id),
    })),
    functions: metadata.functions.map((entry) => ({
      ...entry,
      id: map(entry.id),
      return_type_id: map(entry.return_type_id),
      return_type_relation_id: mapNullable(entry.return_type_relation_id),
      args: entry.args.map((arg) => ({ ...arg, type_id: map(arg.type_id) })),
    })),
    types: metadata.types.map((entry) => ({
      ...entry,
      id: map(entry.id),
      type_relation_id: mapNullable(entry.type_relation_id),
      attributes: entry.attributes.map((attribute) => ({
        ...attribute,
        type_id: map(attribute.type_id),
      })),
    })),
  };

  return { metadata: getGeneration().sortGeneratorMetadata(stable), ids };
}

/** Validates metadata loaded from a snapshot file. */
export async function validateGeneratorMetadata(
  data: unknown,
): Promise<GeneratorMetadata> {
  const { parseGeneratorMetadata } = await metadataModule();

  return parseGeneratorMetadata(data);
}

/**
 * A `GeneratorMetadata` document `gen --metadata` refuses: not JSON, another
 * `GENERATOR_METADATA_VERSION`, or a shape the schema rejects. `gen` exits 65
 * for it, the code `@supabase/typegen` maps to `MetadataRejectedError`.
 */
export class MetadataRejectedError extends Error {
  /** The document's `version`, when it had one. */
  readonly version: unknown;

  constructor(message: string, version?: unknown) {
    super(message);
    this.name = "MetadataRejectedError";
    this.version = version;
  }
}

/**
 * Parses the JSON document an out-of-process generator reads on stdin, checking
 * its `version` against the `GENERATOR_METADATA_VERSION` this release of
 * `@supabase/postgrest-typegen` writes.
 */
export async function parseMetadataDocument(
  text: string,
): Promise<GeneratorMetadata> {
  const { GENERATOR_METADATA_VERSION, parseGeneratorMetadata } =
    await metadataModule();

  let data: unknown;

  try {
    data = JSON.parse(text);
  } catch (cause) {
    throw new MetadataRejectedError(
      text.trim() === ""
        ? "The GeneratorMetadata document is empty."
        : `The GeneratorMetadata document is not JSON: ${errorText(cause)}`,
    );
  }

  const version =
    typeof data === "object" && data !== null && "version" in data
      ? data.version
      : undefined;

  if (version !== GENERATOR_METADATA_VERSION) {
    throw new MetadataRejectedError(
      version === undefined
        ? `The document has no "version", so it is not GeneratorMetadata. better-supabase reads version ${GENERATOR_METADATA_VERSION}.`
        : `The document is GeneratorMetadata version ${JSON.stringify(version)}, and better-supabase reads version ${GENERATOR_METADATA_VERSION} (${TYPEGEN}@${TYPEGEN_VERSION}). Update better-supabase or the tool that wrote the document so both agree.`,
      version,
    );
  }

  try {
    return parseGeneratorMetadata(data);
  } catch (cause) {
    throw new MetadataRejectedError(errorText(cause), version);
  }
}

/** JSON Schema of the metadata contract, embedded in `snapshot-v2.json`. */
export async function generatorJsonSchema(): Promise<Record<string, unknown>> {
  const { generatorMetadataJsonSchema } = await metadataModule();

  // SAFETY: the generator metadata schema is a JSON Schema object with an
  // optional $schema dialect.
  const { $schema: _dialect, ...schema } = generatorMetadataJsonSchema as {
    $schema?: string;
  } & Record<string, unknown>;

  return schema;
}

/** The JSON document out-of-process generators read. */
export async function serializeGenerator(
  metadata: GeneratorMetadata,
): Promise<string> {
  const { serializeGeneratorMetadata } = await metadataModule();

  return serializeGeneratorMetadata(
    getGeneration().sortGeneratorMetadata(metadata),
  );
}

/**
 * Keeps only what belongs to `schemas`, so the Database type matches `supabase
 * gen types --schema ...` for exactly those schemas.
 */
export function restrictSchemas(
  metadata: GeneratorMetadata,
  schemas: readonly string[],
): GeneratorMetadata {
  const keep = new Set(schemas);

  return {
    ...withoutRpcFunctions(metadata),
    schemas: metadata.schemas.filter((schema) => keep.has(schema.name)),
    tables: metadata.tables.filter((table) => keep.has(table.schema)),
    foreignTables: metadata.foreignTables.filter((table) =>
      keep.has(table.schema),
    ),
    views: metadata.views.filter((view) => keep.has(view.schema)),
    materializedViews: metadata.materializedViews.filter((view) =>
      keep.has(view.schema),
    ),
    columns: metadata.columns.filter((column) => keep.has(column.schema)),
    primaryKeys: metadata.primaryKeys.filter((key) => keep.has(key.schema)),
    relationships: metadata.relationships.filter((relationship) =>
      keep.has(relationship.schema),
    ),
    functions: metadata.functions.filter((fn) => keep.has(fn.schema)),
  };
}

export interface DatabaseTypesOptions {
  readonly schemas: readonly string[];
  readonly postgrestVersion: string;
  /** Relation names to keep. Unset keeps every relation in `schemas`. */
  readonly tablesOnly?: readonly string[];
}

/**
 * Drops relations `only` does not name. A name is `table` or `schema.table`.
 * Columns and keys of a dropped relation go with it, and a relationship stays
 * only when both ends stay.
 */
export function restrictTables(
  metadata: GeneratorMetadata,
  only: readonly string[],
): GeneratorMetadata {
  const keep = new Set(only);

  const named = (schema: string, name: string): boolean =>
    keep.has(name) || keep.has(`${schema}.${name}`);

  const keptIds = new Set(
    [
      ...metadata.tables,
      ...metadata.views,
      ...metadata.materializedViews,
      ...metadata.foreignTables,
    ]
      .filter((relation) => named(relation.schema, relation.name))
      .map((relation) => relation.id),
  );

  return {
    ...metadata,
    tables: metadata.tables.filter((table) => named(table.schema, table.name)),
    views: metadata.views.filter((view) => named(view.schema, view.name)),
    materializedViews: metadata.materializedViews.filter((view) =>
      named(view.schema, view.name),
    ),
    foreignTables: metadata.foreignTables.filter((table) =>
      named(table.schema, table.name),
    ),
    columns: metadata.columns.filter((column) => keptIds.has(column.table_id)),
    primaryKeys: metadata.primaryKeys.filter((key) =>
      keptIds.has(key.table_id),
    ),
    relationships: metadata.relationships.filter(
      (relationship) =>
        named(relationship.schema, relationship.relation) &&
        named(relationship.referenced_schema, relationship.referenced_relation),
    ),
  };
}

let oxfmt: Promise<typeof Oxfmt | undefined> | undefined;

/**
 * Oxfmt is an optional peer, loaded on demand; `undefined` when it is not
 * installed.
 */
function getOxfmt(): Promise<typeof Oxfmt | undefined> {
  oxfmt ??= import("oxfmt").catch(() => undefined);

  return oxfmt;
}

/** Whether `database.types.ts` comes out formatted. */
export async function oxfmtInstalled(): Promise<boolean> {
  return (await getOxfmt()) !== undefined;
}

/** Formats like `supabase gen types`, or returns `code` as it is without oxfmt. */
async function formatTypes(code: string): Promise<string> {
  const formatter = await getOxfmt();

  if (!formatter) {
    return code;
  }

  const { code: formatted, errors } = await formatter.format(
    "output.ts",
    code,
    { semi: false, printWidth: 80 },
  );

  if (errors.length > 0) {
    throw new Error(
      `oxfmt failed to format database.types.ts: ${errors.map((error) => error.message).join("; ")}`,
    );
  }

  return formatted;
}

/**
 * Renders `database.types.ts` as `supabase gen types` prints it when oxfmt is
 * installed.
 */
export function generateDatabaseTypes(
  metadata: GeneratorMetadata,
  options: DatabaseTypesOptions,
): Promise<string> {
  const { generateTypescript, sortGeneratorMetadata } = getGeneration();

  const scoped = restrictSchemas(metadata, options.schemas);

  return generateTypescript(
    sortGeneratorMetadata(
      options.tablesOnly === undefined
        ? scoped
        : restrictTables(scoped, options.tablesOnly),
    ),
    {
      postgrestVersion: options.postgrestVersion,
      detectOneToOneRelationships: true,
      format: formatTypes,
    },
  );
}

/**
 * TypeScript type for a column or argument, resolved exactly like the
 * `Database` type does (domains, composites, enums in other schemas).
 */
export function tsTypeOf(
  metadata: GeneratorMetadata,
  schema: string,
  format: string,
  typeSchema?: string,
): string {
  const owner = metadata.schemas.find((entry) => entry.name === schema) ?? {
    id: 0,
    name: schema,
    owner: "",
  };

  return getGeneration().pgTypeToTsType(
    owner,
    format,
    {
      types: metadata.types,
      schemas: metadata.schemas,
      tables: metadata.tables,
      views: metadata.views,
      foreignTables: metadata.foreignTables,
      materializedViews: metadata.materializedViews,
    },
    typeSchema,
  );
}

/**
 * `introspect()` returns every type in the database (hundreds of built-ins).
 * Keep the ones in the read schemas and those referenced by columns, functions
 * and composite attributes; built-in scalars resolve by name. Workaround for
 * TODO(upstream-link: typegen-prune-types): remove once `introspect()` returns
 * only the types the included schemas use.
 */
function pruneTypes(
  metadata: GeneratorMetadata,
  schemas: readonly string[],
): GeneratorMetadata {
  const byId = new Map(metadata.types.map((type) => [type.id, type]));

  const byName = new Map(
    metadata.types.map((type) => [`${type.schema}.${type.name}`, type]),
  );

  const keep = new Set<number>();

  const visit = (id: number | null | undefined): void => {
    if (id === null || id === undefined || keep.has(id)) {
      return;
    }

    const type = byId.get(id);

    if (!type) {
      return;
    }

    keep.add(id);

    for (const attribute of type.attributes) {
      visit(attribute.type_id);
    }
  };

  for (const type of metadata.types) {
    if (schemas.includes(type.schema)) {
      visit(type.id);
    }
  }

  for (const column of metadata.columns) {
    visit(byName.get(`${column.type_schema}.${column.format}`)?.id);
    visit(
      byName.get(`${column.type_schema}.${column.format.replace(/^_/, "")}`)
        ?.id,
    );
  }

  for (const fn of metadata.functions) {
    visit(fn.return_type_id);

    for (const arg of fn.args) {
      visit(arg.type_id);
    }
  }

  return {
    ...metadata,
    types: metadata.types.filter((type) => keep.has(type.id)),
  };
}
