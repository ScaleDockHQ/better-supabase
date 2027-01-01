import type { FieldSpec } from "../../core/table-json-schema.ts";
import type { Casing, SchemaMeta } from "../../schema/types.ts";
import type { GeneratorMetadata, SnapshotExtras } from ".././snapshot.ts";

export type { Casing };

/**
 * Where codegen reads the database from. Without any of these, `$DATABASE_URL`,
 * `$SUPABASE_DB_URL` and then the local stack (`supabase start`) are used.
 */
export interface SourceConfig {
  /** Postgres connection string. */
  readonly dbUrl?: string;
  /**
   * Hosted project ref. Read through the Management API's read-only SQL
   * endpoint, so no database password is needed.
   */
  readonly projectRef?: string;
  /**
   * Management API token for `projectRef`. Defaults to
   * `$SUPABASE_ACCESS_TOKEN`; prefer the env var over committing a token.
   */
  readonly accessToken?: string;
  /**
   * Read a saved `better-supabase gen --save-snapshot` snapshot instead of
   * connecting.
   */
  readonly snapshot?: string;
  /**
   * Read a Supabase Lite project's schema the way Lite runs it, from `[db]
   * driver` in `supabase/config.toml`. On by default when that key is present;
   * `false` reads the database like any other project.
   */
  readonly lite?: boolean;
  /**
   * Read the schema from the project's SQL files: `supabase/migrations`, or the
   * declarative schema files without any, replayed into an in-memory Postgres.
   * `gen` then needs no database, no Docker and no saved snapshot. Needs
   * `@supabase/lite`.
   */
  readonly sql?: boolean;
}

/**
 * A JSON Schema object, or a Standard JSON Schema value (zod 4, valibot,
 * arktype, ...) that can produce one.
 */
export type JsonSchemaSource =
  | Readonly<Record<string, unknown>>
  | {
      readonly "~standard": {
        readonly jsonSchema: {
          readonly input: (options: {
            readonly target: string;
          }) => Record<string, unknown>;
        };
      };
    };

export type JsonTypeConfig =
  | (({ readonly import: string } | { readonly type: string }) & {
      /**
       * Enforced in the database by `better-supabase add jsonb-schemas`
       * (pg_jsonschema). A JSON Schema, a Standard JSON Schema value, or a
       * module reference (`"./schemas.ts#name"`) the CLI loads.
       */
      readonly schema?: JsonSchemaSource | string;
    })
  | {
      /**
       * A module reference (`"./schemas.ts#name"`) to a Standard Schema. The
       * CLI loads it for the pg_jsonschema check and types the column as the
       * schema's output, so one export holds both.
       */
      readonly schema: string;
    };

export interface TableConfig {
  readonly casing?: Casing;
  /** Leave the table out of the generated models. */
  readonly exclude?: boolean;
  /**
   * Keep the table off the Data API on purpose: only `service_role` reaches it.
   * The models are still generated for admin clients, and doctor (BS106) checks
   * that `anon` and `authenticated` have no grants instead of requiring them.
   */
  readonly serviceRole?: boolean;
  /** Rename generated relations: `{ primaryContact: 'contact' }`. */
  readonly relations?: Readonly<Record<string, string>>;
  /**
   * Database names of not-null columns an insert may leave out because the
   * database fills them, for example from a `before insert` trigger. `gen`
   * makes them optional in `InsertOf` and the insert validators.
   */
  readonly insertOptional?: readonly string[];
}

export interface FunctionConfig {
  /**
   * `true`, or the `returns table` columns (database names) that are never
   * null.
   */
  readonly notNull?: true | readonly string[];
  /**
   * The result type of a function that returns `json` or `jsonb`, like
   * `gen.json` for a column. `schema` names a Standard Schema export
   * (`"./path.ts#name"`): the result is typed from it and validated at runtime,
   * as the `@bsb returns` comment tag does. `type` writes a type expression and
   * `import` names an exported type (`"./path.ts#Type"`). A config entry wins
   * over the tag.
   */
  readonly returns?:
    | { readonly schema: string }
    | { readonly type: string }
    | { readonly import: string };
  /** Declared domain error codes (hints) this function may raise. */
  readonly errors?: readonly string[];
  /**
   * Optional mapping from domain error code to Problem Details type URI or
   * code.
   */
  readonly problems?: Readonly<Record<string, string>>;
}

/** Claim names shared by the SQL modules, codegen and the runtime defaults. */
export interface ClaimsConfig {
  /** Top-level claim holding the active tenant id. Defaults to `tenant_id`. */
  readonly tenant?: string;
  /**
   * `scope` of the tenant entries `membership_claims()` writes. Defaults to
   * `tenant`.
   */
  readonly scope?: string;
  /**
   * Claim holding plan features per tenant (`{ [tenantId]: string[] }`).
   * Defaults to `features`.
   */
  readonly features?: string;
  /**
   * Claim the memberships hook (`membership_claims()` or the provider's)
   * writes. Defaults to `memberships`.
   */
  readonly memberships?: string;
  /**
   * Claim holding the caller's permission keys per tenant (`{ [tenantId]:
   * string[] }`), written by `permission_claims()`. The hook sets
   * `<permissions>_truncated` when it left keys out. Defaults to
   * `permissions`.
   */
  readonly permissions?: string;
}

/**
 * Runtime types for columns whose JSON form loses information. Defaults match
 * `supabase gen types`: timestamps as ISO strings, `int8` and `numeric` as
 * numbers.
 */
export interface CodecsConfig {
  /**
   * `'instant'` decodes `timestamptz` columns to `Temporal.Instant` and
   * `timestamp` columns to `Temporal.PlainDateTime`. `'utc'` keeps
   * `timestamptz` columns as strings, always in UTC as ISO 8601 with a `Z` and
   * every fraction digit (`2026-10-21T05:10:00.123456Z`).
   */
  readonly timestamptz?: "string" | "instant" | "utc";
  /** `'bigint'` or `'string'` read `int8` exactly (above 2^53). */
  readonly int8?: "number" | "string" | "bigint";
  /** `'string'` reads `numeric` exactly. */
  readonly numeric?: "number" | "string";
}

export interface GeneratedFile {
  /** Path relative to the project root. */
  readonly path: string;
  readonly contents: string;
}

/**
 * What a generator can provide to `gen` beyond its files. `validators` means
 * the file exports `validators` (`TableValidators`): `gen` imports them into
 * the generated schema and installs `validation`, so writes are checked. Two
 * generators that provide the same capability are a configuration error.
 */
export type GeneratorCapability = "validators";

export type GeneratorSourceKind = "live" | "snapshot" | "metadata";

/** Where the schema metadata came from and which catalog facts it omits. */
export interface GeneratorProvenance {
  readonly source: GeneratorSourceKind;
  /**
   * Catalog facts unavailable from `source` (for example domain constraints,
   * multi-column checks, triggers, policies and grants when `source` is
   * `"metadata"`). Empty for `"live"` and `"snapshot"`.
   */
  readonly unavailable: readonly string[];
}

/**
 * A Postgres type referenced by the configured schemas (including cross-schema
 * dependencies).
 */
export interface GeneratorDependencyType {
  readonly schema: string;
  readonly name: string;
  readonly kind: "enum" | "domain" | "composite" | "other";
  readonly baseType?: { readonly schema: string; readonly name: string };
  readonly enums?: readonly string[];
}

/**
 * The part of the config a generator may read: plain data, with no function and
 * no provider object, so the input survives `structuredClone`.
 */
export interface GeneratorConfigView {
  /** The configured schemas included in `meta`, `introspection` and `extras`. */
  readonly schemas: readonly string[];
  /** The main generated module, relative to the project root. */
  readonly output: string;
  /** `database.types.ts`, relative to the project root. */
  readonly databaseTypesOutput: string;
  readonly casing: Casing;
  /** `gen.json` overrides by `schema.table.column` or `table.column`. */
  readonly json: Readonly<Record<string, unknown>>;
}

/** Module specifiers the generated files import, as data. */
export interface GeneratorImports {
  /** Where files import `better-supabase` runtime helpers from. */
  readonly runtime: string;
}

/**
 * What a generator receives at `apiVersion: 3`. Everything in it is plain,
 * frozen data that `structuredClone` copies, so a generator can run on a worker
 * thread and its output can be cached on a hash of the input.
 */
export interface GeneratorInput {
  readonly meta: SchemaMeta;
  /**
   * The `@supabase/postgrest-typegen` metadata for the configured schemas, the
   * same contract `supabase gen types` is built on.
   */
  readonly introspection: GeneratorMetadata;
  /**
   * Constraints, indexes, policies, triggers and grants scoped to
   * `config.schemas`.
   */
  readonly extras: SnapshotExtras;
  readonly config: GeneratorConfigView;
  readonly imports: GeneratorImports;
  /** How the metadata was obtained and which catalog facts are unavailable. */
  readonly provenance: GeneratorProvenance;
  /** Types referenced by `config.schemas`, including cross-schema dependencies. */
  readonly dependencyTypes: readonly GeneratorDependencyType[];
  /**
   * The tables and enums `gen` emits, with the TypeScript type it wrote for
   * each column (after `json` overrides, codecs and enum unions). Frozen.
   */
  readonly model: GeneratorModel;
}

export interface GeneratorColumn {
  /** Name in rows, after casing. */
  readonly app: string;
  /** Database name. */
  readonly db: string;
  /** TypeScript type without `| null`. */
  readonly tsType: string;
  readonly nullable: boolean;
  /** Optional on insert. */
  readonly optional: boolean;
  /** Generated or identity always: never written. */
  readonly readonly: boolean;
  /** Enum or check-constraint values, when the column has a closed set. */
  readonly values: readonly string[] | undefined;
  readonly json: boolean;
}

export interface GeneratorTable {
  /** Key in `schema.tables` and on the client. */
  readonly key: string;
  readonly schema: string;
  readonly name: string;
  readonly casing: Casing;
  readonly columns: readonly GeneratorColumn[];
}

export interface GeneratorFunctionArg {
  readonly name: string;
  /** TypeScript type, as `$rpc` takes it. */
  readonly tsType: string;
  /** Has a default, so callers may leave it out. */
  readonly optional: boolean;
  /** Enum values, when the argument is an enum (or an array of one). */
  readonly values: readonly string[] | undefined;
}

/** A function `$rpc` calls, with the types `gen` wrote for it. */
export interface GeneratorFunction {
  /** Name on `$rpc`. */
  readonly key: string;
  readonly schema: string;
  readonly args: readonly GeneratorFunctionArg[];
  /** TypeScript type of the result, as `$rpc` returns it. */
  readonly returns: string;
  readonly returnsSet: boolean;
  readonly volatility: "immutable" | "stable" | "volatile";
  /**
   * Fields of a composite result or an inline `returns table` result. Absent
   * for a table row, a scalar and an overload `gen` skips.
   */
  readonly returnsFields?: Readonly<Record<string, FieldSpec>>;
}

/** JSON Schema (draft 2020-12) for one value. */
export type GeneratorJsonSchema = Readonly<Record<string, unknown>>;

/**
 * One field of a block input schema: its scalar kind with the flags and bounds
 * `entitySchema` takes. It never carries a nested `schema`.
 */
export type GeneratorField = FieldSpec;

/** One of a block's input schemas, in the block's default names. */
export interface GeneratorInputSchema {
  /** The type it validates (`TaskInput`). */
  readonly title: string;
  readonly fields: Readonly<Record<string, GeneratorField>>;
  /** The same schema as JSON Schema (draft 2020-12), in its wire form. */
  readonly jsonSchema: GeneratorJsonSchema;
}

/**
 * The inputs a block's client takes for one entity. Each is absent when the
 * block declares none.
 */
export interface GeneratorEntitySchemas {
  /** What creating one takes (`TaskInput`). */
  readonly input?: GeneratorInputSchema;
  /** What updating one takes (`TaskChange`). */
  readonly change?: GeneratorInputSchema;
  /** What listing them takes (`TaskListOptions`). */
  readonly listFilter?: GeneratorInputSchema;
}

export interface GeneratorNoun {
  readonly singular: string;
  readonly plural: string;
}

/** One of an installed block's entities, under the name the config gives it. */
export interface GeneratorBlockEntity {
  /** The entity's key in the block's manifest: its default singular noun. */
  readonly key: string;
  /** The block's own noun (`task`). */
  readonly from: GeneratorNoun;
  /** The noun `blocks.<name>.names` gives it (`task`). */
  readonly to: GeneratorNoun;
  readonly primary: boolean;
  /** The table that holds it, as the SQL names it; undefined when none. */
  readonly table: string | undefined;
  /** `blocks.<name>.names.<entity>.url`, with column placeholders. */
  readonly url: string | undefined;
  readonly schemas: GeneratorEntitySchemas;
}

/** An installed block, with its final names. */
export interface GeneratorBlock {
  readonly name: string;
  /** The schema its tables and functions live in. */
  readonly schema: string;
  /**
   * The block's client in `blocks.generated.ts` (`tasksBlock`) and the subpath
   * its default export comes from, or undefined for blocks with only SQL.
   */
  readonly client:
    | { readonly export: string; readonly subpath: string }
    | undefined;
  readonly entities: readonly GeneratorBlockEntity[];
}

export interface GeneratorModel {
  readonly tables: readonly GeneratorTable[];
  readonly enums: readonly {
    readonly schema: string;
    readonly name: string;
    readonly values: readonly string[];
  }[];
  /** The functions `$rpc` calls, one entry per overload. */
  readonly functions: readonly GeneratorFunction[];
  /** The installed blocks, in config order. */
  readonly blocks: readonly GeneratorBlock[];
}

/** Where a worker thread loads a generator from. */
export interface GeneratorModule {
  /** A package specifier or a `file:` URL that `import()` resolves. */
  readonly specifier: string;
  /** The export that takes the generator's `options` and returns it. */
  readonly export: string;
}

/**
 * Codegen extension point at `apiVersion: 3`. A generator is plain data plus
 * `generate`, so `gen` can cache its files and run it off the main thread.
 * Build one with `defineGenerator` from `better-supabase/generators`, and prove
 * it with `testGeneratorPlugin` from `better-supabase/testing`.
 */
export interface Generator {
  /** The generator contract it targets. `gen` refuses any other version. */
  readonly apiVersion: 3;
  readonly name: string;
  /** The generator's own version; part of its cache key. */
  readonly version: string;
  /**
   * The options it was built with, as JSON-serializable data. Part of its cache
   * key, so two instances with different options never share an entry.
   */
  readonly options?: unknown;
  /**
   * `generate` depends only on its input and `options`, so `gen` may cache its
   * files. A generator without it runs on every pass and is never cached.
   */
  readonly pure?: boolean;
  /**
   * `generate` uses no closure from the config file, so `gen` may run it on a
   * worker thread when `module` says where to load it from.
   */
  readonly workerSafe?: boolean;
  /**
   * The module a worker thread imports to build this generator again: its
   * `export` is called with `options` and returns the generator. Without it a
   * `workerSafe` generator still runs on the main thread.
   */
  readonly module?: GeneratorModule;
  readonly provides?: readonly GeneratorCapability[];
  generate(
    input: GeneratorInput,
  ): readonly GeneratedFile[] | Promise<readonly GeneratedFile[]>;
}

export interface RelationsConfig {
  /**
   * Type a to-one include as `| null` when the related table has row level
   * security, even over a `not null` foreign key, since a policy can hide the
   * related row. `required: true` on the include keeps it non-null. Defaults to
   * `false`.
   */
  readonly nullableUnderRls?: boolean;
}
