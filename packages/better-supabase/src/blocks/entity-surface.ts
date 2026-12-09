/**
 * How the people and code that call the block may change an entity: `editable`
 * has an update, `append-only` is created and never changed, `state-machine`
 * changes only through named transitions (`approve`, `close`), and `read-only`
 * is written by the block itself or by another block.
 */
export type EntityMutability =
  | "editable"
  | "append-only"
  | "state-machine"
  | "read-only";

/** Every `EntityMutability`, for checks and the generated matrix. */
export const ENTITY_MUTABILITIES: readonly EntityMutability[] = [
  "editable",
  "append-only",
  "state-machine",
  "read-only",
];

/** The methods whose event a manifest can declare with `emits`. */
export type EntityMethod =
  | "create"
  | "update"
  | "delete"
  | "archive"
  | "restore"
  | "purge";

/** Every `EntityMethod`, in the order the matrix lists them. */
export const ENTITY_METHODS: readonly EntityMethod[] = [
  "create",
  "update",
  "delete",
  "archive",
  "restore",
  "purge",
];

/**
 * What an erasure request does to the rows of an entity that holds personal
 * data: `delete` removes them, `anonymize` blanks the `personalData` columns
 * and keeps the row (for rows an audit trail or a ledger points at), and `keep`
 * leaves them because a legal duty requires the record (ADR 0899).
 */
export type EntityErase = "delete" | "anonymize" | "keep";

/** Every `EntityErase`, for checks. */
export const ENTITY_ERASES: readonly EntityErase[] = [
  "delete",
  "anonymize",
  "keep",
];

/** How often a partitioned entity table starts a new partition. */
export type EntityPartitionEvery = "month" | "quarter" | "year";

/** Every `EntityPartitionEvery`, for checks. */
export const ENTITY_PARTITION_EVERY: readonly EntityPartitionEvery[] = [
  "month",
  "quarter",
  "year",
];

/**
 * The archive policy of an entity table that grows without bound (ADR 0900):
 * the column the table is partitioned by, how long each partition spans, and
 * what happens to a partition once it is past its retention class.
 */
export interface EntityPartition {
  /** The timestamp column the table is partitioned by, as the client names it. */
  readonly by: string;
  readonly every: EntityPartitionEvery;
  /** `detach` keeps an old partition as a table, `drop` removes it. */
  readonly archive?: "detach" | "drop";
}

/** Whose rows a device holds offline. */
export type EntityOfflineScope =
  /** The rows of the signed-in user (`user_id`). */
  | "user"
  /** The signed-in user's own row (`id`). */
  | "self"
  /** The rows of the organizations the user is an active member of. */
  | "tenant"
  /**
   * The rows of the organizations where the user's roles hold the block's
   * `read`.
   */
  | "readers";

export const ENTITY_OFFLINE_SCOPES: readonly EntityOfflineScope[] = [
  "user",
  "self",
  "tenant",
  "readers",
];

/** A condition every offline row meets: `column = equals` or `column is null`. */
export type EntityOfflineCondition = {
  readonly column: string;
  /** Skips the condition on a table that has no such column. */
  readonly optional?: boolean;
} & (
  | { readonly equals: string; readonly isNull?: never }
  | { readonly isNull: true; readonly equals?: never }
);

/** The table of a join, found by its columns in the files the block renders. */
export interface EntityOfflineJoinTable {
  /** The block that owns the table. Default: the entity's own block. */
  readonly block?: string;
  /** Columns the table declares. The first table with all of them is used. */
  readonly columns?: readonly string[];
  /** Columns the table must not declare. */
  readonly without?: readonly string[];
  /**
   * The table whose primary key ends in `role`: one row per role a member
   * holds.
   */
  readonly roleSet?: true;
}

/**
 * A table or a rule that joins the entity's rows to others, which one scope
 * alone can't state (ADR 1031). Each `kind` is one shape the stream follows:
 *
 * - `owned`: rows of `table` that carry the signed-in user's `user_id`.
 * - `referenced`: rows of `table` whose `column` is the `parentColumn` of a row
 *   the entity syncs.
 * - `member-set`: rows of `table` in the organizations the user belongs to, one
 *   per role a member holds.
 * - `member-organizations`: the organizations the user belongs to, with the
 *   `select`ed columns of `table`.
 * - `readers`: the entity's rows are held to the organizations where the user's
 *   roles hold the block's `read`.
 * - `subject`: the entity's rows are held to the rows of the subjects the app
 *   registers for the types its view keeps, by `typeColumn` and `idColumn`.
 *
 * `optional` skips the stream when the app's schema has no such table.
 */
export type EntityOfflineJoin =
  | {
      readonly kind: "owned";
      readonly stream: string;
      readonly table: EntityOfflineJoinTable;
      readonly optional?: boolean;
    }
  | {
      readonly kind: "referenced";
      readonly stream: string;
      readonly table: EntityOfflineJoinTable;
      readonly column: string;
      readonly parentColumn: string;
      readonly optional?: boolean;
    }
  | {
      readonly kind: "member-set";
      readonly stream: string;
      readonly table: EntityOfflineJoinTable;
      readonly optional?: boolean;
    }
  | {
      readonly kind: "member-organizations";
      readonly stream: string;
      readonly table: EntityOfflineJoinTable;
      readonly select: readonly string[];
      readonly optional?: boolean;
    }
  | { readonly kind: "readers" }
  | {
      readonly kind: "subject";
      readonly typeColumn: string;
      readonly idColumn: string;
    };

/** The rows an offline entity syncs. */
export interface EntityOffline {
  readonly scope: EntityOfflineScope;
  /**
   * The tables and rules that join the entity's rows to others, so the streams
   * of the notification events and preferences, the membership role sets and
   * organizations, and the attachment subject and reader rules are generated
   * from the declaration (ADR 1031).
   */
  readonly join?: readonly EntityOfflineJoin[];
  /** Conditions on the entity's table, added to the scope. */
  readonly where?: readonly EntityOfflineCondition[];
  /**
   * Tables of the block whose name ends with this keep the rows that have no
   * tenant (the system definitions) next to the tenant's.
   */
  readonly systemRows?: string;
}

/** The operations `gen api` writes a route, an OpenAPI operation and a tool for. */
export type EntityApiOperation =
  | "list"
  | "get"
  | "create"
  | "update"
  | "delete";

/** Every `EntityApiOperation`, in the order the generated files list them. */
export const ENTITY_API_OPERATIONS: readonly EntityApiOperation[] = [
  "list",
  "get",
  "create",
  "update",
  "delete",
];

/**
 * The placeholders a call in `EntityApi` may use: the path id, the validated
 * body (the entity's `input` schema on create, `change` on update), the parsed
 * list query (`PageOptions`) and the caller's active organization.
 */
export const ENTITY_API_PLACEHOLDERS: readonly string[] = [
  "$id",
  "$body",
  "$query",
  "$tenant",
];

/**
 * How generated API routes call an entity's client (ADR 1333). Each operation
 * is the call after `db.<instance>.`, written with the
 * `ENTITY_API_PLACEHOLDERS`: `list: "page({ ...$query, organizationId: $tenant
 * })"` over the keyset page (ADR 0749), `get: "get($id)"`, `create: "create({
 * organizationId: $tenant, input: $body })"`. `list` needs the entity's list
 * surface, `create` its `input` schema and `update` its `change` schema. An
 * operation left out gets no route.
 */
export interface EntityApi {
  readonly list?: string;
  readonly get?: string;
  readonly create?: string;
  readonly update?: string;
  readonly delete?: string;
}

/**
 * One entity's declared surface (ADR 0689). Every field is optional so a block
 * can declare what it knows today; later lanes read these fields to generate
 * pages, permission keys and checks.
 */
export interface EntitySurface {
  /** Whether and how the entity changes after it is created. */
  readonly mutability?: EntityMutability;
  /** The columns a list sorts by, by the names the client uses. */
  readonly sorts?: readonly string[];
  /** The columns a list counts distinct values of. */
  readonly facets?: readonly string[];
  /** The columns `page` filters by, each with a list of values (ADR 0749). */
  readonly filters?: readonly string[];
  /** `true` when the entity registers for search, or the searched columns. */
  readonly search?: boolean | readonly string[];
  /**
   * The permission key each verb checks, by verb, as `<block>.<entity>.<verb>`
   * (`{ read: "risks.risk.read" }`). The verbs are `read`, `create`, `update`,
   * `archive`, `delete`, `export`, `import` and `manage`, plus named domain
   * verbs. `gen` adds each key to the permission catalog and grants it to the
   * default roles (ADR 0799).
   */
  readonly permissions?: Readonly<Record<string, string>>;
  /**
   * `"team"` when the entity's rows are visible by record team (ADR 0134), so a
   * list filters by the caller's teams by declaration.
   */
  readonly recordAccess?: "team";
  /** The columns that hold personal data. */
  readonly personalData?: readonly string[];
  /**
   * The column that names the person a row is about, as the client names it.
   * `subjectAccessPlan` reads it with `personalData` (ADR 0899).
   */
  readonly subjectColumn?: string;
  /**
   * What an erasure does to the entity's rows. Absent means `delete` for an
   * entity with `personalData`; an append-only entity must say `anonymize` or
   * `keep` so an erasure never breaks the audit trail (ADR 0899).
   */
  readonly erase?: EntityErase;
  /**
   * The retention class the entity's rows follow: a kind of the
   * `data-lifecycle` retention policies (`audit`, `outbox`, `trash`) or the
   * app's own (ADR 0901).
   */
  readonly retention?: string;
  /** `true` when a legal hold on the retention class stops the entity's purge. */
  readonly legalHold?: boolean;
  /**
   * The column history of the entity, kept by the `field-history` block, so a
   * page shows a history tab by declaration (ADR 0902). `true` for every
   * column, or the columns whose changes are kept.
   */
  readonly history?: boolean | readonly string[];
  /** The archive policy of a table that grows without bound. */
  readonly partition?: EntityPartition;
  /** `true` when the entity's changes reach clients through realtime. */
  readonly realtime?: boolean;
  /**
   * The entity is available offline: `true`, the rules that pick the rows a
   * device holds, from which `powersync streams` writes the stream query (ADR
   * 0926), or `"pack"` when its rows sync only as part of an offline pack the
   * app declares with `definePack` (ADR 1332).
   */
  readonly offline?: boolean | "pack" | EntityOffline;
  /** `true` when every change keeps a version. */
  readonly versioned?: boolean;
  /**
   * `true` when `update` takes an `expectedVersion` (the row's `updatedAt`) and
   * refuses a stale one with a `STALE_WRITE` conflict (ADR 0809).
   */
  readonly expectedVersion?: boolean;
  /**
   * The client methods that take an `idempotencyKey` and claim it through the
   * idempotency block (ADR 0809), such as `["create"]`.
   */
  readonly idempotent?: readonly string[];
  /**
   * The feature flag that turns the entity on (ADR 0922). With `createBlocks({
   * flags })`, each method in `methods` returns `not_found` while the flag is
   * off, so the entity's routes, which call those methods, disappear with it.
   */
  readonly flag?: string;
  /**
   * The plan the tenant must be on for the entity (the provider's
   * `tenantsWithPlan`). With `createBlocks({ plans })`, each method in
   * `methods` returns `not_found` while the tenant is not on it, and `@bsb
   * access plan=` policies on the entity's table use the same set.
   */
  readonly plan?: string;
  /**
   * The client methods that belong to the entity, by name. `flag` gates exactly
   * these; an entity with a `flag` and no `methods` gates nothing and fails the
   * conformance test.
   */
  readonly methods?: readonly string[];
  /** The meter each write counts against. */
  readonly meter?: string;
  /** The plan limit the entity's count is held to. */
  readonly limit?: string;
  /**
   * `bulk(ids, action)` on the entity (ADR 0854): the most ids one call takes,
   * and the actions it accepts. `limit` defaults to 500.
   */
  readonly bulk?: {
    readonly limit?: number;
    readonly actions?: readonly string[];
  };
  /**
   * `export(options)` on the entity (ADR 0855): the CSV streams the rows of
   * `page` under the same filters. `columns` fixes the header and `maxRows`
   * caps the file.
   */
  readonly export?:
    | true
    | { readonly columns?: readonly string[]; readonly maxRows?: number };
  /**
   * Whether each method records an event. `false` marks a mutating method that
   * records none; the conformance test keeps the list of those from growing.
   */
  readonly emits?: Readonly<Partial<Record<EntityMethod, boolean>>>;
  /** How `gen api` calls the entity (ADR 1333). */
  readonly api?: EntityApi;
}

/** A block's entity surfaces, by entity key (its default singular noun). */
export type BlockEntities = Readonly<Record<string, EntitySurface>>;
