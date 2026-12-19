/**
 * The only module that imports `@supabase/postgrest-typegen`. It is alpha, so
 * every use goes through here. It is an optional peer that accepts a range of
 * releases; the CLI is tested against `TYPEGEN_VERSION` and prints a notice for
 * any other. Without it, the functions here throw an install message.
 */
import type * as Generation from "@supabase/postgrest-typegen/generation";
import type * as Oxfmt from "oxfmt";

import type { GeneratorMetadata } from "../../config/index.ts";

import { errorText } from "../core/errors.ts";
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
 * import on demand. The package root builds its arktype schemas on import
 * (about 90 ms), so it loads only when a command validates metadata, not for
 * `--help`. `/introspection` loads no arktype (supabase/sdk#383) and stays lazy
 * only because few commands need it.
 */
const generation: typeof Generation | undefined =
  await import("@supabase/postgrest-typegen/generation").catch(() => undefined);

const getGeneration = (): typeof Generation => generation ?? missing();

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

export interface GeneratorMetadataOptions {
  /**
   * Extra schemas on PostgREST's `db-extra-search-path`
   * (`api.extra_search_path`), used to trace view relationships without
   * exposing those helper schemas in the introspected metadata.
   */
  readonly extraSearchPath?: readonly string[];
}

/** Introspects `schemas`, keeping only the types they reference. */
export async function getGeneratorMetadata(
  db: Queryable,
  schemas: readonly string[],
  options: GeneratorMetadataOptions = {},
): Promise<GeneratorMetadata> {
  const { introspect } = await introspectionModule();

  const extraSearchPath =
    options.extraSearchPath && options.extraSearchPath.length > 0
      ? [...options.extraSearchPath]
      : undefined;

  return pruneTypes(
    withoutRpcFunctions(
      await introspect(db, {
        includedSchemas: [...schemas],
        ...(extraSearchPath === undefined ? {} : { extraSearchPath }),
      }),
    ),
    schemas,
  );
}

/**
 * `rpcFunctions` is derived from `functions`, so it goes stale when the
 * document is filtered. `introspect()` resolves it before `pruneTypes` runs, so
 * it is dropped here and `stabilizeMetadata` resolves it again from the pruned
 * document; `restrictSchemas` and `restrictTables` filter it with the rest.
 * This is what postgrest-typegen documents for a filtered document
 * (supabase/sdk#402).
 */
function withoutRpcFunctions({
  rpcFunctions: _derived,
  ...metadata
}: GeneratorMetadata): GeneratorMetadata {
  return metadata;
}

/** The relations of `metadata`, in the order stabilization keeps. */
const relationsOf = (metadata: GeneratorMetadata) => [
  ...metadata.tables,
  ...metadata.foreignTables,
  ...metadata.views,
  ...metadata.materializedViews,
];

/**
 * Replaces the oids with ids hashed from each object's identity and zeroes size
 * estimates, so a snapshot of the same schema is byte-identical after `supabase
 * db reset` or on another machine, through postgrest-typegen's
 * `stabilizeGeneratorMetadata` (supabase/sdk#385). It resolves `rpcFunctions`
 * before it hashes, because PostgREST's rules recognize json, jsonb and text by
 * their oids, so the result carries them. Returns the relation id mapping for
 * data keyed by the old oids. Throws when a reference points at an object the
 * document does not contain.
 */
export function stabilizeMetadata(metadata: GeneratorMetadata): {
  metadata: GeneratorMetadata;
  ids: ReadonlyMap<number, number>;
} {
  const { sortGeneratorMetadata, stabilizeGeneratorMetadata } = getGeneration();
  const stable = stabilizeGeneratorMetadata(metadata);
  // Stabilization keeps the order of every collection, so entries pair by index.
  const after = relationsOf(stable);
  const ids = new Map<number, number>();

  for (const [index, relation] of relationsOf(metadata).entries()) {
    const id = after[index]?.id;

    if (id !== undefined) {
      ids.set(relation.id, id);
    }
  }

  return { metadata: sortGeneratorMetadata(stable), ids };
}

type RpcFunctions = NonNullable<GeneratorMetadata["rpcFunctions"]>;

/**
 * `rpcFunctions` for a filtered document: the functions of the kept schemas,
 * with references to dropped relations cleared, as resolving them again from
 * that document would leave them. They cannot be resolved again after
 * `stabilizeMetadata`, whose hashed ids no longer name json, jsonb and text
 * (supabase/sdk#402).
 */
function keepRpcFunctions(
  metadata: GeneratorMetadata,
  schemas: ReadonlySet<string> | undefined,
  relationIds: ReadonlySet<number>,
): { rpcFunctions?: RpcFunctions } {
  if (metadata.rpcFunctions === undefined) {
    return {};
  }

  const relation = (id: number | null): number | null =>
    id !== null && relationIds.has(id) ? id : null;

  return {
    rpcFunctions: metadata.rpcFunctions
      .filter((fn) => schemas === undefined || schemas.has(fn.schema))
      .map((fn) => ({
        ...fn,
        overloads: fn.overloads.map((overload) => ({
          ...overload,
          args: overload.args.map((arg) => ({
            ...arg,
            relation_id: relation(arg.relation_id),
          })),
          returns: {
            ...overload.returns,
            relation_id: relation(overload.returns.relation_id),
          },
          computed_field_of: relation(overload.computed_field_of),
        })),
      })),
  };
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
  const { rpcFunctions: _all, ...rest } = metadata;

  const relationIds = new Set(
    relationsOf(metadata)
      .filter((relation) => keep.has(relation.schema))
      .map((relation) => relation.id),
  );

  return {
    ...rest,
    ...keepRpcFunctions(metadata, keep, relationIds),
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
  /**
   * Explicit default schema for the generated TypeScript `DefaultSchema` alias.
   * Omitted when unset so the default stays byte-compatible with `supabase gen
   * types`.
   */
  readonly defaultSchema?: string;
}

/**
 * Drops relations `only` does not name. A name is `table` or `schema.table`.
 * Columns and keys of a dropped relation go with it, a relationship stays only
 * when both ends stay, and `rpcFunctions` stop pointing at it.
 */
export function restrictTables(
  metadata: GeneratorMetadata,
  only: readonly string[],
): GeneratorMetadata {
  const keep = new Set(only);

  const named = (schema: string, name: string): boolean =>
    keep.has(name) || keep.has(`${schema}.${name}`);

  const keptIds = new Set(
    relationsOf(metadata)
      .filter((relation) => named(relation.schema, relation.name))
      .map((relation) => relation.id),
  );

  return {
    ...metadata,
    ...keepRpcFunctions(metadata, undefined, keptIds),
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
      ...(options.defaultSchema === undefined
        ? {}
        : { defaultSchema: options.defaultSchema }),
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
 * Keep the ones in the read schemas and those referenced by columns, functions,
 * domains and composite attributes; built-in scalars resolve by name.
 * postgrest-typegen leaves pruning to the consumer (supabase/sdk#405).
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

    visit(type.base_type_id);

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

    if (column.domain) {
      visit(byName.get(`${column.domain.schema}.${column.domain.name}`)?.id);
    }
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
