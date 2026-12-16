import type { GeneratorMetadata } from "./generator-metadata.ts";

export type {
  GeneratorMetadata,
  PostgresColumn,
  PostgresFunction,
  PostgresFunctionArg,
  RpcFunction,
  RpcFunctionArg,
  RpcFunctionOverload,
  RpcFunctionReturns,
  RpcReturnColumn,
  RpcTypeReference,
} from "./generator-metadata.ts";

/**
 * What `better-supabase gen --save-snapshot` reads from Postgres. `generator`
 * is the `@supabase/postgrest-typegen` contract (the same metadata behind
 * `supabase gen types`); `extras` holds what that contract leaves out. Codegen
 * and doctor both work from this snapshot, so either can run offline from a
 * saved file.
 */
export interface Snapshot {
  readonly $schema?: string;
  readonly version: 3;
  /** Every schema that was read, including helper schemas for doctor. */
  readonly schemas: readonly string[];
  readonly generator: GeneratorMetadata;
  readonly extras: SnapshotExtras;
}

/** Catalog details `GeneratorMetadata` does not carry. */
export interface SnapshotExtras {
  readonly tables: readonly ExtrasTable[];
  readonly buckets: readonly SnapshotBucket[];
  /** Tables in the `supabase_realtime` publication, as `schema.table`. */
  readonly realtime: readonly string[];
  /**
   * `alter role ... set` values for the Data API roles (`authenticator`), such
   * as `pgrst.db_aggregates_enabled`. Absent in older snapshots.
   */
  readonly roleSettings?: Readonly<
    Record<string, Readonly<Record<string, string>>>
  >;
  /**
   * Functions that policies in the read schemas call, plus functions in those
   * schemas with `set` options. Absent in older snapshots.
   */
  readonly functions?: readonly ExtrasFunction[];
  /**
   * The Postgres functions `supabase/config.toml` configures as Auth hooks, in
   * any schema. Absent in older snapshots and without a `config.toml`.
   */
  readonly hooks?: readonly ExtrasHook[];
  /**
   * The bodies (`pg_proc.prosrc`) of the functions behind the sessions block's
   * `bootstrap` entries, keyed by `schema.name`, so `gen` can derive the tables
   * each payload reads. Absent when no entry names a function.
   */
  readonly functionSources?: Readonly<Record<string, string>>;
  /**
   * Comments of the functions in the read schemas, keyed by
   * `schema.name(signature)`. Version 2 snapshots hold only the comments with a
   * gen tag (`@notNull`). Absent when no function has a comment.
   */
  readonly functionComments?: Readonly<Record<string, string>>;
  /**
   * Every function in the read schemas that no extension owns, with who may
   * call it and whether a policy or a trigger does, for `config functions` and
   * doctor BS643. Absent in older snapshots.
   */
  readonly functionInventory?: readonly InventoryFunction[];
  /**
   * Comments of the columns of views and materialized views in the read
   * schemas, by `schema.view` and then column. Absent in version 2 snapshots
   * and when no view column has a comment.
   */
  readonly viewColumnComments?: Readonly<
    Record<string, Readonly<Record<string, string>>>
  >;
  /**
   * Domains that the read schemas' functions and columns use, with what typegen
   * does not report: a NOT NULL domain is never null, and its checks bound the
   * value. The base type is `base_type_id` in `generator.types`. Absent when
   * nothing uses a domain.
   */
  readonly domains?: readonly ExtrasDomain[];
  /**
   * Set when the snapshot comes from a `GeneratorMetadata` document alone (`gen
   * --metadata`): unique keys, checks and foreign keys are inferred from the
   * columns and relationships, and the rest is empty, so doctor skips the rules
   * that read it.
   */
  readonly fromMetadata?: true;
}

export interface ExtrasDomain {
  readonly schema: string;
  readonly name: string;
  /** Declared `not null`. */
  readonly notNull: boolean;
  /**
   * `CHECK` constraints on the domain, as `pg_get_constraintdef` prints them.
   * Absent in snapshots that predate column domains.
   */
  readonly checks?: readonly string[];
}

/** An `[auth.hook.<name>]` with a `pg-functions://` URI. */
export interface ExtrasHook {
  /** `custom_access_token`, `send_email`, ... */
  readonly hook: string;
  readonly schema: string;
  readonly name: string;
  /** Every overload with that name; empty when the function does not exist. */
  readonly functions: readonly ExtrasHookFunction[];
}

export interface ExtrasHookFunction extends ExtrasFunction {
  /**
   * Of `supabase_auth_admin`, `authenticated` and `anon`, the roles that may
   * execute it (directly or through `public`).
   */
  readonly execute: readonly string[];
  /** Whether `public` may execute it (the default until revoked). */
  readonly publicExecute: boolean;
  /** Of the same roles, those with `usage` on its schema. */
  readonly schemaUsage: readonly string[];
  /** The function body (`pg_proc.prosrc`). Absent in snapshots that predate it. */
  readonly source?: string;
}

/** A function of the read schemas, with what calls it. */
export interface InventoryFunction {
  readonly schema: string;
  readonly name: string;
  /** Identity arguments, e.g. `organization uuid`. */
  readonly signature: string;
  /** Which of `anon`, `authenticated` and `service_role` may execute it. */
  readonly execute: readonly string[];
  /** A policy expression calls it. */
  readonly policy: boolean;
  /** It returns `trigger` or a trigger runs it. */
  readonly trigger: boolean;
}

/** A function as doctor needs it for RLS checks, in any schema. */
export interface ExtrasFunction {
  readonly schema: string;
  readonly name: string;
  /** Identity arguments, e.g. `organization uuid`. */
  readonly signature: string;
  /** `sql`, `plpgsql`, `c`, ... */
  readonly language: string;
  readonly volatility: "immutable" | "stable" | "volatile";
  readonly securityDefiner: boolean;
  /** `set` options, e.g. `{ statement_timeout: '5s' }`. */
  readonly settings: Readonly<Record<string, string>>;
  /**
   * Which of `anon` and `authenticated` may execute it. Absent in older
   * snapshots.
   */
  readonly execute?: readonly string[];
}

export interface ExtrasTable {
  /** Table oid, matching `GeneratorMetadata.tables[].id`. */
  readonly id: number;
  readonly schema: string;
  readonly name: string;
  /** Primary key columns in key order. */
  readonly primaryKey: readonly string[];
  readonly uniques: readonly CatalogUnique[];
  readonly foreignKeys: readonly {
    readonly name: string;
    readonly onDelete: ForeignKeyAction;
    readonly onUpdate: ForeignKeyAction;
    /** `deferrable`. Absent in version 2 snapshots and when not deferrable. */
    readonly deferrable?: true;
    /** `initially deferred`. Absent unless the key is. */
    readonly initiallyDeferred?: true;
    /** `match full` or `match partial`. Absent for `match simple`. */
    readonly match?: "full" | "partial";
  }[];
  readonly checks: readonly CatalogCheck[];
  readonly indexes: readonly CatalogIndex[];
  readonly policies: readonly CatalogPolicy[];
  readonly triggers: readonly CatalogTrigger[];
  readonly grants: readonly CatalogGrant[];
  /** Absent in snapshots taken before column grants were introspected. */
  readonly columnGrants?: readonly CatalogColumnGrant[];
  /**
   * Postgres estimates at least `LARGE_TABLE_ROWS` rows; the `unbounded-read`
   * lint reads it.
   */
  readonly large?: true;
  /** The partitioned parent as `schema.name`, when the table is a partition. */
  readonly partitionOf?: string;
}

export type ForeignKeyAction =
  | "no action"
  | "restrict"
  | "cascade"
  | "set null"
  | "set default";

export interface CatalogUnique {
  readonly name: string;
  readonly columns: readonly string[];
}

export interface CatalogCheck {
  readonly name: string;
  readonly definition: string;
  /**
   * The columns the constraint covers (`pg_constraint.conkey`), so a check
   * links to its column. Absent in version 2 snapshots and for a check on the
   * whole row.
   */
  readonly columns?: readonly string[];
}

export interface CatalogIndex {
  readonly name: string;
  readonly columns: readonly string[];
  readonly unique: boolean;
  readonly primary: boolean;
  readonly partial: boolean;
  /** Access method (`btree`, `gin`, `gist`, ...). Absent in older snapshots. */
  readonly method?: string;
  /**
   * The `where` of a partial index, as Postgres prints it. Absent in older
   * snapshots.
   */
  readonly predicate?: string | null;
  /**
   * Each key as Postgres prints it, set only when one names an operator class,
   * a collation or an expression the plain column doesn't have.
   */
  readonly keys?: readonly string[];
}

export interface CatalogPolicy {
  readonly name: string;
  readonly command: "all" | "select" | "insert" | "update" | "delete";
  readonly roles: readonly string[];
  readonly permissive: boolean;
  readonly using: string | null;
  readonly check: string | null;
  /**
   * Functions the policy expressions call, as `schema.name`, from `pg_depend`.
   * Absent in older snapshots.
   */
  readonly functions?: readonly string[];
}

export interface CatalogTrigger {
  readonly name: string;
  readonly timing: "before" | "after" | "instead of";
  readonly events: readonly ("insert" | "update" | "delete" | "truncate")[];
  readonly level: "row" | "statement";
  readonly function: string;
  /** The `create trigger` arguments, when there are any. */
  readonly args?: readonly string[];
  /**
   * The function's body, only for functions that call `realtime.send()` or
   * `realtime.broadcast_changes()`, other than `broadcast_topic()`.
   */
  readonly source?: string;
  /** The function's comment, for the same functions as `source`. */
  readonly comment?: string;
  /**
   * Columns a row-level `before insert` trigger's PL/pgSQL function assigns on
   * `new`. Absent when unknown (another language or a whole-row assignment) and
   * for every other trigger.
   */
  readonly fills?: readonly string[];
  /**
   * The trigger doesn't fire in a normal session (`tgenabled` other than `O` or
   * `A`). Absent when it fires, and in older snapshots.
   */
  readonly disabled?: true;
  /** The trigger has a `when` condition. Absent without one. */
  readonly conditional?: true;
  /** The columns of an `update of` trigger. Absent for any update. */
  readonly updateOf?: readonly string[];
  /**
   * Columns the trigger comment's `better-supabase:guards(...)` marker names,
   * which doctor BS213 treats as protected. Absent without a marker.
   */
  readonly guards?: readonly string[];
}

export interface CatalogGrant {
  readonly role: string;
  readonly privileges: readonly string[];
}

/**
 * A column-level `select`, `insert` or `update` grant to `anon` or
 * `authenticated`.
 */
export interface CatalogColumnGrant {
  readonly column: string;
  readonly role: string;
  readonly privileges: readonly string[];
}

export interface SnapshotBucket {
  readonly id: string;
  readonly public: boolean;
  readonly fileSizeLimit: number | null;
  readonly allowedMimeTypes: readonly string[] | null;
  /** `versioning_status`; absent when Storage has no versioning. */
  readonly versioning?: "DISABLED" | "ENABLED" | "SUSPENDED" | null;
  /** `lifecycle_configuration`; absent when Storage has no lifecycles. */
  readonly lifecycle?: unknown;
}

/**
 * The snapshot joined into one record per table, function and enum. Codegen and
 * doctor read this view rather than the raw snapshot.
 */
export interface Catalog {
  readonly schemas: readonly string[];
  readonly tables: readonly CatalogTable[];
  readonly enums: readonly CatalogEnum[];
  readonly functions: readonly CatalogFunction[];
  readonly buckets: readonly SnapshotBucket[];
  readonly realtime: readonly string[];
}

export interface CatalogTable {
  readonly id: number;
  readonly schema: string;
  readonly name: string;
  /** Materialized views count as views; foreign tables as tables. */
  readonly kind: "table" | "view";
  readonly rls: boolean;
  readonly forceRls: boolean;
  readonly replicaIdentity: "DEFAULT" | "INDEX" | "FULL" | "NOTHING" | null;
  /** Inserts work (always true for tables). */
  readonly insertable: boolean;
  /** Updates work (always true for tables). */
  readonly updatable: boolean;
  readonly comment: string | null;
  readonly columns: readonly CatalogColumn[];
  readonly primaryKey: readonly string[];
  readonly uniques: readonly CatalogUnique[];
  readonly foreignKeys: readonly CatalogForeignKey[];
  readonly checks: readonly CatalogCheck[];
  readonly indexes: readonly CatalogIndex[];
  readonly policies: readonly CatalogPolicy[];
  readonly triggers: readonly CatalogTrigger[];
  readonly grants: readonly CatalogGrant[];
  /** Absent in snapshots taken before column grants were introspected. */
  readonly columnGrants?: readonly CatalogColumnGrant[];
  /** The partitioned parent as `schema.name`, when the table is a partition. */
  readonly partitionOf?: string;
}

export interface CatalogColumn {
  readonly name: string;
  /** Type name; the element type for arrays (`uuid`, `int8`, `note_kind`). */
  readonly udt: string;
  /** Raw type name as Postgres reports it (`_text` for `text[]`). */
  readonly format: string;
  readonly typeSchema: string;
  readonly isArray: boolean;
  readonly isEnum: boolean;
  /**
   * The domain the column is typed as, or an array column's element; `udt`,
   * `format` and `typeSchema` name the base type. Absent without a domain.
   */
  readonly domain?: { readonly schema: string; readonly name: string };
  readonly nullable: boolean;
  /**
   * The database fills the column when an insert leaves it out: a default, an
   * identity, a generated column or an `@hasDefault` line in its comment.
   */
  readonly hasDefault: boolean;
  readonly default: string | null;
  readonly identity: "always" | "by default" | null;
  readonly generated: boolean;
  readonly updatable: boolean;
  readonly comment: string | null;
}

export interface CatalogForeignKey {
  readonly name: string;
  readonly columns: readonly string[];
  readonly refSchema: string;
  readonly refTable: string;
  readonly refColumns: readonly string[];
  readonly oneToOne: boolean;
  readonly onDelete: ForeignKeyAction;
  readonly onUpdate: ForeignKeyAction;
  readonly deferrable?: true;
  readonly initiallyDeferred?: true;
  readonly match?: "full" | "partial";
}

export interface CatalogEnum {
  readonly schema: string;
  readonly name: string;
  readonly values: readonly string[];
}

export interface CatalogFunction {
  readonly schema: string;
  readonly name: string;
  /** Signature that tells overloads apart, e.g. `a integer, b text`. */
  readonly signature: string;
  readonly args: readonly CatalogFunctionArg[];
  /** Columns for `returns table (...)` functions. */
  readonly returnsTable:
    | readonly {
        readonly name: string;
        readonly udt: string;
        /** Schema of the column's type, when typegen knows it. */
        readonly typeSchema?: string;
        /** The column's type is a NOT NULL domain. */
        readonly notNull?: true;
      }[]
    | null;
  /** Return type name (`int4`, `_text`, a table's row type). */
  readonly returns: string;
  /** Schema of the return type, when typegen knows it. */
  readonly returnsSchema?: string;
  /** `schema.table` when the function returns rows of a table or view. */
  readonly returnsRelation: string | null;
  readonly returnsSet: boolean;
  readonly volatility: "immutable" | "stable" | "volatile";
  readonly securityDefiner: boolean;
  readonly language: string;
  /** `search_path` from `SET search_path`, or `null` when unset. */
  readonly searchPath: string | null;
  /** The function's comment. */
  readonly comment?: string;
  /**
   * The function body, when the catalog captured it. Gen infers a not-null
   * result from a `coalesce` return. A config `notNull` or an `@notNull` tag
   * still wins.
   */
  readonly source?: string;
}

export interface CatalogFunctionArg {
  readonly name: string;
  readonly udt: string;
  /** Schema of the argument's type, when typegen knows it. */
  readonly typeSchema?: string;
  readonly isArray: boolean;
  readonly hasDefault: boolean;
}
