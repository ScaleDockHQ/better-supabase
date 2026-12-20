import type {
  AnyModuleNames,
  BlockSqlNameSet,
  NamesOf,
} from "../blocks/name-registry.ts";
import type { BlockOptionsRegistry } from "../blocks/options-registry.ts";
import type { SubjectTeam } from "./types/subjects.ts";

/**
 * Payload keys per event type: a row column name, or a `{ sql }` expression
 * reading the row as `{row}`.
 */
export type EventPayloadColumns = Readonly<
  Record<string, Readonly<Record<string, string | { readonly sql: string }>>>
>;

/** Per-block event customization (`blocks.<name>.events`). */
export interface BlockEventsOption {
  readonly payload?: EventPayloadColumns;
  /**
   * Naming style for event types emitted by this block (`"kebab"` writes
   * `purchase-order.status-changed`).
   */
  readonly style?: "snake" | "kebab";
  /** Explicit rename map from block event type to application event type. */
  readonly rename?: Readonly<Record<string, string>>;
  /** Block event types that should not be recorded to the outbox. */
  readonly off?: readonly string[];
}

/**
 * `blocks` in `better-supabase.config.ts`: how each SQL module maps onto the
 * app's database. A module's contract (the functions other modules and the
 * TypeScript side call) stays the same in every mode; only the tables behind it
 * change.
 */

/**
 * `managed`: the module writes its tables, functions and views, and leaves
 * alone every table the app's schema already has (`ownTables`), writing its
 * functions over that table instead. `custom`: the app implements the contract
 * functions itself; the module writes nothing and doctor checks the signatures
 * (BS307).
 */
export type BlockMode = "managed" | "custom";

/**
 * Who a block's rows belong to. `tenant`: a tenant, checked through the access
 * contract (`can`, `tenant_ids_with`). `user`: the signed-in user, whose id the
 * scope column holds. `none`: one shared space every signed-in user reads and
 * writes. Blocks that need tenants run only in `tenant`.
 */
export type BlockScope = "tenant" | "user" | "none";

export const BLOCK_SCOPES: readonly BlockScope[] = ["tenant", "user", "none"];

/**
 * Whose policies govern the app's tables a block runs over. `block`: the block
 * adds its `bsb_` policies where none of the app's covers them. `app`: it adds
 * none, permissive or restrictive, and still writes its functions, triggers,
 * indexes and grants.
 */
export type OwnTablePolicies = "block" | "app";

/** The restrictive tenant scope policies (ADR 0099, 0104). */
export interface TenantScopeConfig {
  /**
   * Database roles the tenant scope lets through, such as `supabase_auth_admin`
   * for a `security invoker` access token hook, which runs without
   * `auth.uid()`. The policies stay `to public`; each role is an `or
   * current_user = ...` branch. Defaults to none.
   */
  readonly exemptRoles?: readonly string[];
}

/**
 * A new name for one of a block's entities: its singular `name`, an irregular
 * plural and, for an entity the block registers as a subject, the URL of one
 * row with `{column}` placeholders.
 */
export interface EntityConfig<Columns extends string = string> {
  /** Defaults to the entity's own name. */
  readonly name?: string;
  /** Defaults to the English plural of `name`. */
  readonly plural?: string;
  /**
   * The page `subject_url` returns, with `{column}` placeholders from the
   * entity's logical columns: `/tasks/{id}`. A list page needs none.
   */
  // `string & {}` keeps a path without placeholders next to the templates.
  readonly url?: `${string}{${Columns}}${string}` | (string & {});
  /** `false` keeps the entity out of `config.recordTypes`. */
  readonly subject?: false;
  /**
   * What the entity's subject registers for search (ADR 0831). The block's
   * default is the subject's title column and the body columns its manifest
   * entity names; `title` and `body` replace them with logical columns of the
   * entity's table, and `false` keeps the subject out of search.
   */
  readonly search?:
    | false
    | { readonly title?: Columns; readonly body?: readonly Columns[] };
  /**
   * The record team of the subject the entity registers, as
   * `subjects.<type>.team` sets it for a type of your own: the users and teams
   * on a record's team get `actions` on it.
   */
  readonly team?: SubjectTeam;
  /**
   * Log reads of the subject the entity registers in the audit log, as
   * `subjects.<type>.auditReads` does for a type of your own.
   */
  readonly auditReads?: boolean;
}

/**
 * `blocks.<name>.names`: entity to its new name, e.g. `{ task: "ticket" }`, or
 * the new name of the block's primary entity alone (`"task"`). The module's
 * tables, columns, functions, events, permission keys, hooks and TypeScript
 * names follow.
 */
export type EntitiesConfig<Names extends BlockSqlNameSet = AnyModuleNames> =
  | ([Names["primary"]] extends [never] ? never : string)
  | ([keyof Names["entities"]] extends [never]
      ? never
      : {
          readonly [E in keyof Names["entities"]]?:
            | string
            | EntityConfig<Names["entities"][E]>;
        });

/**
 * `blocks.<instance>.on`: the record types an attachable block attaches to, as
 * a list of type names or keyed by type name with settings for each.
 */
export type InstanceOn =
  | readonly string[]
  | Readonly<Record<string, Readonly<Record<string, unknown>>>>;

/**
 * What makes a `blocks` entry an instance: the block it installs, the record
 * types it attaches to and the instances its dependencies resolve to.
 */
export interface InstanceKeys {
  /**
   * The block this entry installs. Defaults to the key, so `tags: {}` is the
   * `tags` block; `labels: { block: "tags" }` installs it a second time.
   */
  readonly block?: string;
  /** The record types it attaches to. Defaults to every record type. */
  readonly on?: InstanceOn;
  /**
   * Dependency block to the instance it uses, e.g. `{ pipelines:
   * "maintenanceStages" }`. Needed only when the dependency is installed more
   * than once.
   */
  readonly uses?: Readonly<Record<string, string>>;
}

/**
 * A `columns` entry: the column's name, `null` for an optional column the table
 * lacks, or `{ column, required: true }` to name an optional column the table
 * must have.
 */
export type ColumnMapping =
  | string
  | null
  | { readonly column: string; readonly required?: boolean };

/**
 * `config` with each `{ column, required }` entry of `columns` replaced by its
 * name, and the required ones listed in `requiredColumns`.
 */
export function withColumnNames<T extends BlockConfig>(config: T): T {
  // SAFETY: `columns` maps logical tables to logical columns to a mapping.
  const columns = config.columns as
    | Readonly<
        Record<string, Readonly<Record<string, ColumnMapping>> | undefined>
      >
    | undefined;

  if (
    columns === undefined ||
    !Object.values(columns).some((table) =>
      Object.values(table ?? {}).some(
        (entry) => entry !== null && typeof entry === "object",
      ),
    )
  ) {
    return config;
  }

  const required: Record<string, string[]> = {};

  const flat = Object.fromEntries(
    Object.entries(columns).map(([table, entries]) => [
      table,
      Object.fromEntries(
        Object.entries(entries ?? {}).map(([logical, entry]) => {
          if (entry === null || typeof entry === "string") {
            return [logical, entry];
          }

          if (entry.required === true) {
            required[table] = [...(required[table] ?? []), logical];
          }

          return [logical, entry.column];
        }),
      ),
    ]),
  );

  // SAFETY: the flat form is the same shape with the objects replaced by names.
  return { ...config, columns: flat, requiredColumns: required };
}

/**
 * Options every module takes; `Options` types `options`
 * (`blocks.<module>.options`) and `Names` the names the other keys accept.
 */
export interface BlockConfig<
  Options extends object = Readonly<Record<string, unknown>>,
  Names extends BlockSqlNameSet = AnyModuleNames,
> extends InstanceKeys {
  readonly mode?: BlockMode;
  /**
   * Schema of the module's functions and managed tables. Defaults to
   * `sql.schema`, then `better_supabase`.
   */
  readonly schema?: string;
  /**
   * Logical table to `table` or `schema.table`, e.g. `{ memberships:
   * 'public.organization_users' }`. An unqualified name is in `schema`. `null`
   * marks an optional table the app doesn't have.
   */
  readonly tables?: {
    readonly [T in keyof Names["tables"]]?: string | null;
  };
  /**
   * Logical table to logical column to column name, e.g. `{ memberships: {
   * tenant: 'organization_id', role: 'role_id' } }`. `null` marks an optional
   * column the adopted table doesn't have.
   */
  readonly columns?: {
    readonly [T in keyof Names["tables"]]?: {
      readonly [C in Names["tables"][T]]?: ColumnMapping;
    };
  };
  /**
   * The `{ column, required: true }` mappings of `columns`, by logical table,
   * set when the config resolves. A name for an optional column that equals the
   * module's default is a no-op unless it is listed here.
   */
  readonly requiredColumns?: Readonly<Record<string, readonly string[]>>;
  /**
   * Logical table to logical column to the values the app's column stores for
   * each label the block writes or compares, e.g. `{ events: { status: {
   * cancelled: 'canceled' } } }`. A list maps one label to several app values
   * (the first is written, each reads as the label); `null` marks a label the
   * app does not support, so a write of it fails with `VALUE_UNSUPPORTED`. Only
   * columns a block lists as typed take values; its docs page names them.
   */
  readonly values?: {
    readonly [T in keyof Names["tables"]]?: {
      readonly [C in Names["tables"][T]]?: Readonly<
        Record<string, string | readonly string[] | null>
      >;
    };
  };
  /** Type of tenant ids: `uuid` (default), `text`, `bigint` or `integer`. */
  readonly idType?: string;
  /** Who the block's rows belong to. Defaults to `sql.scope`, then `tenant`. */
  readonly scope?: BlockScope;
  /**
   * Whose policies govern every table of the app's that the block runs over:
   * `block` adds the block's `bsb_` policies where none of the app's covers
   * them, `app` adds none, permissive or restrictive. Defaults to
   * `sql.ownTablePolicies`, then `block`.
   */
  readonly ownTablePolicies?: OwnTablePolicies;
  /** The block's tenant scope policies. Defaults to `sql.tenantScope`. */
  readonly tenantScope?: TenantScopeConfig;
  /**
   * Function name to the name the module writes it under, e.g. `{
   * create_organization: 'start_company' }`. Keys are the default names; an
   * unknown function is an error. `blocks.permissions.functions` is the custom
   * model's templates instead.
   */
  readonly functions?: { readonly [F in Names["functions"]]?: string };
  /**
   * Module action to permission key, checked through the access contract, e.g.
   * `{ invite: 'organization.members.invite' }`.
   */
  readonly permissions?: { readonly [A in Names["actions"]]?: string };
  /** New names for the block's entities. */
  readonly entities?: EntitiesConfig<Names>;
  /**
   * Module-specific options, typed from the block manifest's options schema;
   * each module's docs page lists them.
   */
  readonly options?: Options;
  /**
   * The app's optional `before_*` and `after_*` functions the module calls when
   * they exist, e.g. `after_organization_create(organization, user)`. They are
   * looked up in `schema` (default `public`); `functions` maps a hook name to
   * another function, e.g. `{ after_organization_create:
   * 'app.seed_organization' }`.
   */
  readonly hooks?: {
    readonly schema?: string;
    readonly functions?: { readonly [H in Names["hooks"]]?: string };
  };
  /**
   * Whether the module writes its events to the outbox (`emit_event`) when the
   * `outbox` module is installed. Defaults to true. `payload` adds columns of
   * the event's row to an event's payload, keyed by event type and then by
   * payload key, e.g. `{ payload: { "task.created": { customerId: "customer_id"
   * } } }`. A value is a column name, or `{ sql }` for an expression that reads
   * the row as `{row}`, such as a lookup in a joined table.
   */
  readonly events?: boolean | BlockEventsOption;
  /**
   * Whether the module writes its actions to the audit log (`audit_event`) and
   * gets row audit triggers on its tables when the `audit` module is installed.
   * Defaults to true.
   */
  readonly audit?: boolean;
  /**
   * Timers of the block to switch off, by name, such as `{ expire: false }` on
   * `consents`. Doctor (BS508) and the wiring checklist leave them out; pass
   * the same map to `blockSchedules(blocks, { consents: { expire: false } })`.
   */
  readonly schedules?: { readonly [name: string]: false };
  /**
   * A schema for the Data API, such as `api`: the module writes a `security
   * invoker` wrapper there for each of its functions that `anon` or
   * `authenticated` may execute (or only those in `functions`, plus the ones
   * the block's TypeScript client calls), so `rpcTransport(supabase, { schema:
   * "api" })` reaches them without exposing the module schema (doctor BS312).
   * Defaults to `sql.api`; `false` writes no wrappers even when `sql.api` is
   * set.
   */
  readonly api?:
    | string
    | false
    | { readonly schema: string; readonly functions?: readonly string[] };
  /**
   * Index names this block should not create, when the app's own index already
   * covers them. Each name is the `create index` name, such as
   * `invoices_tenant_status_idx`. A name the module does not create is an
   * error. Doctor BS390 reports an index that is a prefix of another.
   */
  readonly indexes?: { readonly skip?: readonly string[] };
  /**
   * Typed columns for the subjects of a block table that keeps a `subject_type`
   * and `subject_id` pair, by logical table and then by subject type, such as
   * `{ shipments: { order: "order_id" } }`. Each adds a stored generated column
   * that holds the id while the row's subject is of that type, with a foreign
   * key to the subject's table and an index, so the database rejects an id of
   * no row and PostgREST can embed the subject. The block's functions keep
   * reading the pair. A type registered in `config.recordTypes` takes its
   * table, id column and id type from there.
   */
  readonly subjectColumns?: {
    readonly [T in keyof Names["tables"]]?: Readonly<
      Record<string, string | SubjectColumnConfig>
    >;
  };
}

/** One entry of `blocks.<name>.subjectColumns.<table>`. */
export interface SubjectColumnConfig {
  /** The generated column's name, such as `order_id`. */
  readonly column: string;
  /**
   * The subject's table, `table` or `schema.table`. Defaults to the table
   * `config.recordTypes.<type>` registers.
   */
  readonly table?: string;
  /** The subject table's id column. Defaults to the registry's, then `id`. */
  readonly id?: string;
  /**
   * The id column's type: `uuid`, `bigint`, `integer` or `text`. Defaults to
   * the registry's, then to the type the app's schema files declare.
   */
  readonly idType?: "uuid" | "bigint" | "integer" | "text";
  /**
   * What deleting the subject row does to the block's rows: `cascade` deletes
   * them, `restrict` refuses the delete while rows point at it. Defaults to
   * `cascade` when the registry sets `cascade: true`, else `restrict`.
   */
  readonly onDelete?: "cascade" | "restrict";
  /**
   * Key the column together with the block table's tenant, so a row can only
   * point at a subject of its own tenant. The subject table needs a unique
   * index on its tenant column and id.
   */
  readonly sameTenant?: boolean;
}

/**
 * Where the active tenant of a request comes from. Every source counts only
 * while the caller is a member, so a stale claim or setting grants nothing.
 */
export type ActiveTenantSource =
  /** The `claims.tenant` claim, written by `switch_organization`. */
  | "claim"
  /**
   * A TypeScript resolver (`ServerOptions.tenant`), e.g. from a URL slug (the
   * default). The server sends it as the `bsb-tenant` header, then the
   * `claims.tenant` claim is the fallback.
   */
  | "resolver"
  /**
   * A profile column keyed by the user id, e.g.
   * `public.profiles.active_organization_id`.
   */
  | { readonly profileColumn: string; readonly key?: string };

/**
 * URL tenancy: the tenant comes from the request (a slug), not a stored
 * setting.
 */
export const DEFAULT_ACTIVE_TENANT: ActiveTenantSource = "resolver";

/**
 * The access contract every module checks permissions through: `can(scope, id,
 * permission)`, `tenant_ids_with(permission)`, `is_platform(permission)` and
 * `can_user(user, scope, id, permission)`.
 */
/**
 * A table whose row says whether a tenant or a user is active. Needs
 * `disabledAt`, `status` with `active`, or both.
 */
export interface DisabledRow {
  /** `schema.table`. */
  readonly table: string;
  /** The column holding the tenant id or the user id. */
  readonly id: string;
  /** A nullable timestamp column; a row with a value is disabled. */
  readonly disabledAt?: string;
  /** A status column; only a row whose value is in `active` is active. */
  readonly status?: string;
  readonly active?: readonly string[];
}

export interface AccessBlockConfig<
  Options extends object = Readonly<Record<string, unknown>>,
  Names extends BlockSqlNameSet = AnyModuleNames,
> extends Omit<BlockConfig<Options, Names>, "functions"> {
  /**
   * `roles`: a fixed role list from `roles` (the default without
   * `authorization`; with it, `provider` is the default). `catalog`: role,
   * permission and override tables (`tables.roles`, `permissions`,
   * `rolePermissions`, `overrides`, `platformAssignments`). `provider`: the
   * functions of the config's `authorization` provider. `custom`: expression
   * templates in `functions`.
   */
  readonly model?: "roles" | "catalog" | "provider" | "custom";
  /**
   * `roles` model: role name to permission keys. `*` grants everything and
   * `prefix.*` a prefix. Defaults to owner, admin, member and viewer.
   */
  readonly roles?: Readonly<Record<string, readonly string[]>>;
  /**
   * `custom` model: SQL expressions with `{scope}`, `{id}`, `{permission}` and
   * `{user}` placeholders, e.g. `{ can:
   * 'public.authorize_scope({scope}::public.scope_type, {id}, {permission})'
   * }`.
   */
  readonly functions?: {
    readonly can?: string;
    readonly tenantIdsWith?: string;
    readonly isPlatform?: string;
    readonly canUser?: string;
    /**
     * `{tenant}` and `{role}`: whether the caller may assign the role. Required
     * by the `custom` model. The `provider` model defaults to the provider's
     * `canAssign`; without either, only the service role assigns roles unless
     * the `tenant` module is installed, and doctor BS411 warns.
     */
    readonly canAssign?: string;
    /**
     * `{user}`, `{tenant}` and `{role}`: whether that user may assign the role,
     * for SQL that acts later for a stored user (an invitation accept checking
     * the inviter again), as `can_assign_as`. The `provider` model defaults to
     * the provider's `canAssignFor`.
     */
    readonly canAssignFor?: string;
    /**
     * `{permission}` and `{tenant}`: the user ids that hold the permission in
     * the tenant, for the `custom` model's notification audiences.
     */
    readonly holdersOf?: string;
    /** `{user}`: the permission claim for the access token hook. */
    readonly permissionClaims?: string;
  };
  /**
   * `roles` model: the JWT claim holding the caller's platform permission keys
   * (an array). Defaults to `platform_permissions`.
   */
  readonly platformClaim?: string;
  /**
   * OAuth scope to the permission keys it grants a delegated token (a
   * `client_id`, or an `act` chain that is not a support or impersonation
   * level). The access functions refuse every key the token's scopes don't map
   * to, whatever the user holds. A scope without an entry grants the key with
   * its own name; map a scope to `["*"]` to grant everything. Merged over
   * `authorization.delegation.scopes`.
   */
  readonly scopes?: Readonly<Record<string, readonly string[]>>;
  /**
   * The OAuth scopes each client may use, by `client_id` (`'*'` for clients not
   * named): a list, or `true` for every scope. A scope its client may not use
   * grants nothing. Without an entry and without `'*'`, a client may use only
   * the scopes `scopes` maps, or every scope when none are mapped. Merged over
   * `authorization.delegation.clients`.
   */
  readonly clients?: Readonly<Record<string, true | readonly string[]>>;
  /**
   * Permission keys only a signed-in user gets: the access functions refuse
   * them to an API key (`api_key`), an OAuth client (`client_id`) and an `act`
   * chain, whatever its scopes, and `create_api_key` refuses them as scopes.
   * Added to the keys of the built-in interactive-only operations (ownership
   * transfer, organization deletion, impersonation, platform invitations, SSO)
   * and `authorization.delegation.interactiveOnly`.
   */
  readonly interactiveOnly?: readonly string[];
  /**
   * What disables a tenant or a user. A string is a column that disables when
   * set, as `schema.table.column`, keyed by the table's `id` (tenant) or the
   * column named in `userKey` (user). An object is an active row: only a row
   * whose `disabledAt` is null and whose `status` is in `active` is active, and
   * a missing row counts as disabled. Disabled tenants and users get no
   * permissions. Under the `provider` model both default to the provider's
   * `suspension`, and a value set here replaces the provider's for that
   * subject. Doctor BS409 warns when the two use different forms, since a
   * missing row then lets the subject through in one and disables it in the
   * other.
   */
  readonly disabled?: {
    readonly tenant?: string | DisabledRow;
    readonly user?: string | DisabledRow;
    readonly userKey?: string;
  };
  readonly activeTenant?: ActiveTenantSource;
}

/** A block name, a key of the block options registry. */
export type BlockName = Extract<keyof BlockOptionsRegistry, string>;

/** One block's config, with `options` and names typed from the block. */
export type BlockConfigOf<M extends BlockName> = M extends "permissions"
  ? AccessBlockConfig<BlockOptionsRegistry[M], NamesOf<M>>
  : BlockConfig<BlockOptionsRegistry[M], NamesOf<M>>;

/**
 * An instance under its own key: the block it names in `block`, checked by
 * `defineConfig` against that block's options and names.
 */
export interface NamedInstance extends InstanceKeys {
  readonly block?: BlockName;
  readonly [key: string]: unknown;
}

/**
 * `blocks` in the config, keyed by instance. A key that is a block name
 * installs that block, with `options` typed from its manifest's options schema;
 * any other key names an instance and sets `block`.
 */
export type BlocksConfig = {
  readonly [M in BlockName]?: BlockConfigOf<M>;
} & { readonly [instance: string]: NamedInstance | undefined };

/**
 * `blocks` keyed by any module name, as the resolved config and the SQL
 * renderer read it.
 */
export interface AnyBlocksConfig {
  readonly permissions?: AccessBlockConfig;
  /**
   * `AccessBlockConfig` is listed so a `permissions` entry fits the index
   * signature.
   */
  readonly [module: string]: BlockConfig | AccessBlockConfig | undefined;
}

/**
 * Block configs built at runtime (a preset, a `/create` design) as the typed
 * `BlocksConfig`. `resolveConfig` checks every module, table, column, function
 * and entity name, so nothing this skips at compile time goes unchecked.
 */
export function asBlocksConfig(blocks: AnyBlocksConfig): BlocksConfig {
  // SAFETY: the config checks in resolveConfig validate every key at runtime.
  return blocks as BlocksConfig;
}

/**
 * The tenant's new singular name (`blocks.memberships.names.organization`), or
 * `undefined` while it is `organization`. `blocks` may be the config's list of
 * block names, which renames nothing.
 */
export function tenantNameOf(
  blocks: AnyBlocksConfig | readonly string[] | undefined,
): string | undefined {
  if (blocks === undefined || isNameList(blocks)) {
    return undefined;
  }

  const entities = blocks["memberships"]?.entities;

  if (entities === undefined || typeof entities === "string") {
    return undefined;
  }

  const value = entities["organization"];

  return typeof value === "string" ? value : value?.name;
}

function isNameList(
  blocks: AnyBlocksConfig | readonly string[],
): blocks is readonly string[] {
  return Array.isArray(blocks);
}

/** A module's config with defaults applied. */
export interface ResolvedBlock {
  readonly mode: BlockMode;
  readonly schema: string;
  readonly tables: Readonly<Record<string, string | null>>;
  readonly columns: Readonly<
    Record<string, Readonly<Record<string, string | null>>>
  >;
  /** `values`, unchecked; the module context checks it against its tables. */
  readonly values?: Readonly<Record<string, unknown>>;
  readonly idType?: string;
  readonly scope?: BlockScope;
  /** `ownTablePolicies`, with its default. */
  readonly ownTablePolicies: OwnTablePolicies;
  /** `tenantScope.exemptRoles`, empty by default. */
  readonly tenantScopeExempt: readonly string[];
  readonly functions: Readonly<Record<string, string>>;
  readonly permissions: Readonly<Record<string, string>>;
  readonly options: Readonly<Record<string, unknown>>;
  readonly hooks: {
    readonly schema: string;
    readonly functions: Readonly<Record<string, string>>;
  };
  readonly events: boolean;
  readonly eventPayload: EventPayloadColumns;
  readonly eventStyle: "snake" | "kebab";
  readonly eventRename: Readonly<Record<string, string>>;
  readonly eventOff: readonly string[];
  readonly audit: boolean;
  readonly api?: {
    readonly schema: string;
    readonly functions?: readonly string[];
  };
  /** `subjectColumns`, unchecked; the render checks it against the tables. */
  readonly subjectColumns?: Readonly<Record<string, unknown>>;
}

const MODULE_SCHEMA = "better_supabase";

/** `record` without the keys a typed config leaves `undefined`. */
function defined<V>(
  record: { readonly [key: string]: V | undefined } | undefined,
): Readonly<Record<string, V>> {
  return Object.fromEntries(
    Object.entries(record ?? {}).filter(
      (entry): entry is [string, V] => entry[1] !== undefined,
    ),
  );
}

export function resolveBlock(config: BlockConfig = {}): ResolvedBlock {
  return {
    mode: config.mode ?? "managed",
    schema: config.schema ?? MODULE_SCHEMA,
    tables: defined(config.tables),
    columns: Object.fromEntries(
      Object.entries(defined(config.columns)).map(([table, columns]) => [
        table,
        Object.fromEntries(
          Object.entries(defined(columns)).map(([logical, entry]) => [
            logical,
            entry === null || typeof entry === "string" ? entry : entry.column,
          ]),
        ),
      ]),
    ),
    ...(config.values === undefined ? {} : { values: config.values }),
    ...(config.idType === undefined ? {} : { idType: config.idType }),
    ...(config.scope === undefined ? {} : { scope: config.scope }),
    ownTablePolicies: config.ownTablePolicies ?? "block",
    tenantScopeExempt: config.tenantScope?.exemptRoles ?? [],
    functions: defined(config.functions),
    permissions: defined(config.permissions),
    options: config.options ?? {},
    hooks: {
      schema: config.hooks?.schema ?? "public",
      functions: defined(config.hooks?.functions),
    },
    events: config.events !== false,
    eventPayload:
      typeof config.events === "object" ? (config.events.payload ?? {}) : {},
    eventStyle:
      typeof config.events === "object"
        ? (config.events.style ?? "snake")
        : "snake",
    eventRename:
      typeof config.events === "object" ? (config.events.rename ?? {}) : {},
    eventOff:
      typeof config.events === "object" ? (config.events.off ?? []) : [],
    audit: config.audit ?? true,
    ...(config.subjectColumns === undefined
      ? {}
      : { subjectColumns: config.subjectColumns }),
    ...(config.api === undefined || config.api === false
      ? {}
      : {
          api:
            typeof config.api === "string"
              ? { schema: config.api }
              : config.api,
        }),
  };
}
