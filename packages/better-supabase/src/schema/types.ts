import type { AnyPlugin } from "../core/plugin.ts";
import type { BucketLifecycle } from "../storage/versioning.ts";
import type { ContractIdentity } from "./contract.ts";

export type Casing = "snake" | "camel";

/** Runtime metadata for one column. Keyed by the app (cased) column name. */
export interface ColumnMeta {
  /** Database column name. */
  readonly db: string;
  /** Postgres type name (`uuid`, `text`, `timestamptz`, `note_kind`). */
  readonly type: string;
  /** `gen` leaves it out when it is `false`. */
  readonly nullable?: boolean;
  /**
   * An insert may leave the column out: it has a default, a `before insert`
   * trigger can fill it, or `tables.<t>.insertOptional` lists it. `gen` leaves
   * it out when it is `false`, which keeps it out of the bundle of a page.
   */
  readonly hasDefault?: boolean;
  readonly generated?: boolean;
  /** Identity column; `'always'` columns can't be written. */
  readonly identity?: "always" | "by default";
  /**
   * `false` when inserts can't set this column (generated, identity always,
   * view).
   */
  readonly insertable?: false;
  /** `false` when updates can't set this column. */
  readonly updatable?: false;
  /**
   * `false` when signed-in users can't read the column (an app table column
   * with `access: "server"`). Reads without `select` leave it out; the service
   * role can still select it by name.
   */
  readonly selectable?: false;
  readonly array?: boolean;
  /**
   * Element nullability when `array` is `true` and the element type is a domain
   * (`true` rejects null elements; `false` permits null elements). Omitted when
   * element nullability metadata is absent.
   */
  readonly elementNotNull?: boolean;
  /**
   * Domain CHECK bounds on elements when `array` is `true` and the element type
   * is a constrained domain.
   */
  readonly elementBounds?: Pick<
    ColumnMeta,
    | "minimum"
    | "exclusiveMinimum"
    | "maximum"
    | "exclusiveMaximum"
    | "minLength"
    | "maxLength"
  >;
  readonly json?: boolean;
  /** Allowed values for enum columns and CHECK-constraint unions. */
  readonly enum?: readonly string[];
  /** How values are decoded from the wire (see the `codecs` config). */
  readonly codec?: Codec;
  /**
   * Attributes of a composite type, keyed by attribute name. Nested attributes
   * are nullable: the catalog does not record their nullability.
   */
  readonly fields?: Readonly<Record<string, ColumnMeta>>;
  /** A domain CHECK bound, applied by the generated validators. */
  readonly minimum?: number;
  readonly exclusiveMinimum?: number;
  readonly maximum?: number;
  readonly exclusiveMaximum?: number;
  readonly minLength?: number;
  readonly maxLength?: number;
  /**
   * Listed in `config.sensitive`; the `noSensitiveSelect` rule guards reads of
   * it.
   */
  readonly sensitive?: true;
  /**
   * Bucket id of the objects this text column points to
   * (`config.storagePaths`).
   */
  readonly storage?: string;
  /** The column's `COMMENT ON`, without its `@example` and `@deprecated` lines. */
  readonly description?: string;
  /** The column's comment has a `@deprecated` line. */
  readonly deprecated?: true;
}

/**
 * Runtime representation for a column: `instant` decodes `timestamptz` to
 * `Temporal.Instant`, `plainDateTime` decodes `timestamp` to
 * `Temporal.PlainDateTime`, and `bigint` and `string` read the exact text of
 * `int8`/`numeric` values.
 */
export type Codec =
  | "instant"
  | "plainDateTime"
  | "bigint"
  | "string"
  | "utcString";

export interface RelationMeta {
  /** App key of the target table. */
  readonly table: string;
  readonly kind: "one" | "many";
  readonly nullable: boolean;
  /** Foreign key constraint name, used as the PostgREST embed hint. */
  readonly foreignKey: string;
  /** App column names on the source table. */
  readonly columns: readonly string[];
  /** App column names on the target table. */
  readonly references: readonly string[];
  /** `forward`: this table holds the FK. `reverse`: the target holds it. */
  readonly direction: "forward" | "reverse";
  /**
   * What deleting the referenced row does to the referencing rows, when it
   * changes them.
   */
  readonly onDelete?: "cascade" | "set null" | "set default";
}

export interface TableFlags {
  /** App column holding the soft-delete timestamp. */
  readonly softDelete?: string;
  readonly timestamps?: {
    readonly createdAt?: string;
    readonly updatedAt?: string;
  };
  /** App column holding the tenant id. */
  readonly tenant?: string;
  readonly actor?: {
    readonly createdBy?: string;
    readonly updatedBy?: string;
    /** The admin behind an impersonated write; `null` otherwise. */
    readonly impersonatedBy?: string;
  };
  /** App column used for optimistic concurrency, usually `updatedAt`. */
  readonly version?: string;
}

export interface TableMeta {
  /** App key of the table (`customerTags` in camel casing). */
  readonly key: string;
  /** Database table name. */
  readonly name: string;
  readonly schema: string;
  readonly kind: "table" | "view";
  readonly columns: Readonly<Record<string, ColumnMeta>>;
  /** App column names. */
  readonly primaryKey: readonly string[];
  /** Constraint name to app column names. */
  readonly uniqueKeys: Readonly<Record<string, readonly string[]>>;
  readonly relations: Readonly<Record<string, RelationMeta>>;
  readonly flags: TableFlags;
  /** The table's `COMMENT ON`, without its `@example` and `@deprecated` lines. */
  readonly description?: string;
  /** The table's comment has a `@deprecated` line. */
  readonly deprecated?: true;
  /**
   * Who reads the same rows, from the authorization provider's `tables`:
   * `tenant` when every caller who holds `permissions` in a tenant does, `row`
   * when the select policy also filters by row. Absent when the provider
   * doesn't list the table.
   */
  readonly share?: TableShare;
}

/** `TableMeta.share`. */
export interface TableShare {
  readonly kind: "tenant" | "row";
  readonly permissions: readonly string[];
}

export interface FunctionMeta extends FunctionSignature {
  readonly name: string;
  readonly schema: string;
  /**
   * Every signature of an overloaded function, in signature order. The fields
   * above describe the first one; `$rpc` picks the signature whose argument
   * names match the call.
   */
  readonly overloads?: readonly FunctionSignature[];
}

export interface FunctionSignature {
  readonly args: readonly {
    readonly name: string;
    readonly type: string;
    /** The argument has a default; set in `overloads` only. */
    readonly optional?: boolean;
  }[];
  readonly returns: string;
  readonly returnsSet: boolean;
  readonly volatility: "immutable" | "stable" | "volatile";
  /**
   * How `$rpc` decodes the returned rows, present when decoding changes them:
   * the rows of a table (by app key), or a `returns table (...)` record.
   */
  readonly result?: FunctionResult;
  /**
   * Standard Schema export that `$rpc` uses to check a jsonb result. Set from
   * an `@bsb returns=./file.ts#Schema` comment.
   */
  readonly returnsSchema?: string;
}

export type FunctionResult =
  | { readonly table: string }
  | { readonly columns: readonly ResultColumn[] };

/** A column of a `returns table (...)` result. */
export interface ResultColumn {
  /** Database name, the key PostgREST returns. */
  readonly db: string;
  /** App name, when the casing changes it. */
  readonly name?: string;
  readonly codec?: Codec;
}

export interface SchemaMeta {
  readonly version: 1;
  /** The contract this schema was built from (`contractSchema`). */
  readonly contract?: ContractIdentity;
  readonly casing: Casing;
  readonly tables: Readonly<Record<string, TableMeta>>;
  /**
   * The tables are not all listed: a module registers each one it uses
   * (`client.table(customers)`), so a page only carries the tables it imports.
   * `defineSchema` copies `tables` so registering never changes a module's
   * constant. Only the browser client of a split layout sets it.
   */
  readonly lazyTables?: true;
  readonly enums: Readonly<Record<string, readonly string[]>>;
  readonly functions: Readonly<Record<string, FunctionMeta>>;
  /**
   * Loads `functions` on the first `rpc` call, for a schema that keeps them out
   * of startup.
   */
  readonly getFunctions?: () => Promise<Readonly<Record<string, FunctionMeta>>>;
  /**
   * Loads one table the first time a repository method runs, for a schema that
   * keeps its tables out of startup.
   */
  readonly tableGetters?: Readonly<
    Record<string, () => Promise<TableMeta & { readonly key: string }>>
  >;
  readonly buckets?: Readonly<Record<string, BucketMeta>>;
  readonly topics?: Readonly<Record<string, string>>;
  /**
   * Tables that broadcast change signals (`config.realtime.tables`), keyed by
   * app key.
   */
  readonly realtime?: Readonly<Record<string, RealtimeTableMeta>>;
  /** Claim names from `config.claims` that differ from the defaults. */
  readonly claims?: Partial<ClaimsMeta>;
  /**
   * Where the sessions block's `bootstrap_<name>` wrappers are callable, when
   * that isn't `better_supabase`: its `api` schema (`sql.api` by default), else
   * its own `schema`.
   */
  readonly bootstrap?: BootstrapMeta;
  /**
   * The functions a `share: "tenant"` fill may call, by database name, from the
   * authorization provider's `sharedFunctions`. It stays on the startup
   * metadata so a share decision never waits for `getFunctions`.
   */
  readonly functionShares?: Readonly<Record<string, FunctionShare>>;
}

/** `SchemaMeta.functionShares`. */
export interface FunctionShare {
  readonly schema: string;
  /** App keys of the tables the function reads. */
  readonly tables: readonly string[];
  readonly permissions: readonly string[];
}

/** `SchemaMeta.bootstrap`: the schema `bsb.currentUser()` calls by default. */
export interface BootstrapMeta {
  readonly schema: string;
  /**
   * The tables each `bootstrap_<rpc>` payload reads, declared on the entry's
   * `tables` or derived from its function body. `bsb.currentUser({ rpc })` tags
   * its cache entry with them, so `bsb:<table>@<tenant>` invalidation reaches
   * it.
   */
  readonly tables?: Readonly<Record<string, readonly string[]>>;
}

/** The claim names the SQL modules, codegen and runtime defaults agree on. */
export interface ClaimsMeta {
  /** Top-level claim holding the active tenant id. Defaults to `tenant_id`. */
  readonly tenant: string;
  /**
   * `scope` of the tenant entries in the `memberships` claim. Defaults to
   * `tenant`.
   */
  readonly scope: string;
  /**
   * Claim holding plan features per tenant (`{ [tenantId]: string[] }`).
   * Defaults to `features`.
   */
  readonly features: string;
  /**
   * Claim holding the caller's memberships (`{ scope, id, role }[]`). Defaults
   * to `memberships`.
   */
  readonly memberships: string;
  /**
   * Claim holding permission keys per tenant (`{ [tenantId]: string[] }`).
   * Defaults to `permissions`.
   */
  readonly permissions: string;
  /**
   * Claim the hook sets to `true` when it left permission keys out, from the
   * provider's `tokenHook.truncatedClaim`. Defaults to
   * `<permissions>_truncated`.
   */
  readonly permissionsTruncated?: string;
  /**
   * Claim the hook sets to `true` when `team_ids` is not the user's whole list:
   * the sessions hook option, then `tokenHook.teamIdsTruncatedClaim`. Defaults
   * to `team_ids_truncated`.
   */
  readonly teamIdsTruncated?: string;
}

export interface RealtimeTableMeta {
  /** App column whose value scopes the broadcast topic. */
  readonly tenant?: string;
  /** App column of the row's user (`realtime.users`): the topic is per user. */
  readonly user?: string;
}

export type BucketPolicyName = "tenant" | "owner" | "public" | "none";

/**
 * SQL templates a Storage or Realtime policy calls instead of the access
 * contract, usually an authorization provider's (`authorization.functions`).
 * `{permission}` is the key as a literal and `{scope}` the policy's scope.
 */
export interface AccessPolicySql {
  /**
   * The ids of the `{scope}` instances where the caller holds `{permission}`,
   * as a set.
   */
  readonly idsWith: string;
  /** Whether the caller holds `{permission}` platform-wide. */
  readonly isPlatform: string;
}

/**
 * A policy through the SQL modules' [access
 * contract](/docs/blocks/permissions): `tenant_ids_with(permission)` for the
 * tenant id in the path, or `is_platform(permission)`. Works with every access
 * model. With `sql`, it calls those templates instead, for any scope they
 * take.
 */
export interface AccessBucketPolicy {
  readonly access: {
    /** Downloads, signed URLs, renders and metadata reads. */
    readonly read: string;
    /** Listing; without it `read` covers listing too. */
    readonly list?: string;
    /** Uploads, updates and moves; also deletes unless `delete` is set. */
    readonly write: string;
    readonly delete?: string;
  };
  /**
   * `tenant` (default) checks the path's tenant segment; `platform` checks
   * platform permissions. With `sql`, any scope name its templates take.
   */
  readonly scope?: string;
  /**
   * 1-based path segment holding the scope id. Defaults to the
   * `{organizationId}` segment.
   */
  readonly segment?: number;
  /**
   * The templates to call, or `"provider"` for `authorization.functions` from
   * the config, which `gen` copies in.
   */
  readonly sql?: AccessPolicySql | "provider";
}

/**
 * An access topic policy: `select` (receive) and `insert` (send) on
 * `realtime.messages`.
 */
export interface AccessTopicPolicy {
  readonly receive: string;
  /** Lets clients send on the topic with this permission. */
  readonly send?: string;
  /** As for {@link AccessBucketPolicy}. */
  readonly scope?: string;
  /**
   * 1-based `:`-separated topic segment holding the scope id. Defaults to the
   * `{organizationId}` segment.
   */
  readonly segment?: number;
  /** As for {@link AccessBucketPolicy}. */
  readonly sql?: AccessPolicySql | "provider";
}

export interface BucketMeta {
  readonly id: string;
  readonly public: boolean;
  readonly path: string | readonly [string, ...string[]];
  readonly policy?: BucketPolicyName | AccessBucketPolicy;
  /**
   * Claim paths for the tenant policy, when `config.claims.tenant` is not the
   * default.
   */
  readonly tenant?: { readonly claim: readonly string[] };
  readonly fileSizeLimit?: string;
  readonly allowedMimeTypes?: readonly string[];
  readonly versioning?: boolean;
  readonly lifecycle?: BucketLifecycle;
}

// ---------------------------------------------------------------------------
// Type-level model descriptions, written as literal types by `better-supabase gen`.

export interface RelationTypes {
  readonly table: string;
  readonly kind: "one" | "many";
  readonly nullable: boolean;
}

export interface ModelFlags {
  readonly softDelete?: string;
  readonly timestamps?: true;
  readonly tenant?: string;
  readonly actor?: true;
  readonly version?: string;
}

export interface ModelTypes {
  readonly Row: object;
  readonly Insert: object;
  readonly Update: object;
  readonly Relations: object;
  readonly PrimaryKey: PropertyKey;
  readonly UniqueKeys: object;
  /** CHECK constraint names. */
  readonly Checks?: string;
  /** Foreign key constraint names on this table. */
  readonly ForeignKeys?: string;
  readonly Flags: ModelFlags;
}

export type AnyModels = { readonly [table: string]: ModelTypes };

export type FunctionTypes = {
  readonly Args: object;
  readonly Returns: unknown;
};

export type AnyFunctions = { readonly [name: string]: FunctionTypes };

/**
 * Carries the model types next to the runtime metadata. Created by
 * `defineSchema` in the generated module.
 */
export interface Schema<
  M extends AnyModels = AnyModels,
  D = unknown,
  F extends AnyFunctions = AnyFunctions,
  S extends string = string,
  E = unknown,
> {
  readonly meta: SchemaMeta;
  /**
   * The repository extensions of the installed blocks (`trashExtension()`,
   * ...). `createSupabase(schema)` installs them first.
   */
  readonly extensions?: readonly AnyPlugin[];
  /** Phantom. Never present at runtime. */
  readonly "~types"?: {
    readonly models: M;
    readonly database: D;
    readonly functions: F;
    /** The `config.recordTypes` type names. */
    readonly subjects: S;
    /** The repository extensions' types, as `.use()` collects them. */
    readonly extensions: E;
  };
}

/**
 * Columns of `T` that `Insert` can set: generated columns (`?: never` in
 * `Insert`) are left out.
 */
export type WritableColumns<M extends AnyModels, T extends keyof M> = [
  M[T]["Insert"],
] extends [never]
  ? never
  : {
      [K in keyof M[T]["Insert"]]-?: [
        Exclude<M[T]["Insert"][K], undefined>,
      ] extends [never]
        ? never
        : K;
    }[keyof M[T]["Insert"]];

/**
 * Columns of `T` the database fills (generated or identity `always`): in `Row`,
 * never in `Insert`.
 */
export type GeneratedColumns<M extends AnyModels, T extends keyof M> = [
  M[T]["Insert"],
] extends [never]
  ? never
  : Exclude<keyof M[T]["Insert"], WritableColumns<M, T>>;

export type ModelsOf<S> = S extends Schema<infer M> ? M : never;

export type DatabaseOf<S> = S extends Schema<AnyModels, infer D> ? D : never;

export type FunctionsOf<S> =
  S extends Schema<AnyModels, unknown, infer F> ? F : never;

/**
 * The schema's subject types (`config.recordTypes`), `string` without a
 * registry.
 */
export type SubjectTypeOf<S> =
  S extends Schema<AnyModels, unknown, AnyFunctions, infer T> ? T : string;

/** One subject: its type and its id as text. */
export interface RecordRef<T extends string = string> {
  readonly type: T;
  readonly id: string;
}

export type TableKey<M extends AnyModels> = Extract<keyof M, string>;

export type Row<M extends AnyModels, T extends keyof M> = M[T]["Row"];

export type Insert<M extends AnyModels, T extends keyof M> = M[T]["Insert"];

export type Update<M extends AnyModels, T extends keyof M> = M[T]["Update"];

export type Relations<
  M extends AnyModels,
  T extends keyof M,
> = M[T]["Relations"];

export type Flags<M extends AnyModels, T extends keyof M> = M[T]["Flags"];

export type PrimaryKeyColumn<M extends AnyModels, T extends keyof M> = Extract<
  M[T]["PrimaryKey"],
  keyof Row<M, T>
>;

export type UniqueKeyName<M extends AnyModels, T extends keyof M> = Extract<
  keyof M[T]["UniqueKeys"],
  string
>;

type UniqueKeyColumns<
  M extends AnyModels,
  T extends keyof M,
  K extends keyof M[T]["UniqueKeys"],
> = Extract<
  M[T]["UniqueKeys"][K] extends readonly (infer C)[] ? C : never,
  keyof Row<M, T>
>;

/**
 * Values for exactly one unique key: the primary key columns, or the columns of
 * one named unique constraint or unique index.
 */
export type UniqueWhere<M extends AnyModels, T extends keyof M> =
  | { readonly [C in PrimaryKeyColumn<M, T>]: Row<M, T>[C] }
  | {
      [K in keyof M[T]["UniqueKeys"]]: {
        readonly [C in UniqueKeyColumns<M, T, K>]: Row<M, T>[C];
      };
    }[keyof M[T]["UniqueKeys"]];

/** Every unique constraint name in the schema, for `isConflict`. */
export type UniqueConstraint<M extends AnyModels> = {
  [T in keyof M]: Extract<keyof M[T]["UniqueKeys"], string>;
}[keyof M];

/** Every CHECK constraint name in the schema, for `isCheck`. */
export type CheckConstraint<M extends AnyModels> = {
  [T in keyof M]: M[T] extends { readonly Checks: infer C extends string }
    ? C
    : never;
}[keyof M];

/** Every foreign key constraint name in the schema, for `isForeignKey`. */
export type ForeignKeyConstraint<M extends AnyModels> = {
  [T in keyof M]: M[T] extends { readonly ForeignKeys: infer C extends string }
    ? C
    : never;
}[keyof M];

type IsUnion<T, U = T> = T extends unknown
  ? [U] extends [T]
    ? false
    : true
  : never;

/** A single value for single-column keys, an object for composite keys. */
export type PrimaryKeyValue<M extends AnyModels, T extends keyof M> =
  true extends IsUnion<PrimaryKeyColumn<M, T>>
    ? { readonly [K in PrimaryKeyColumn<M, T>]: Row<M, T>[K] }
    : Row<M, T>[PrimaryKeyColumn<M, T>];

export type Simplify<T> = { [K in keyof T]: T[K] } & {};
