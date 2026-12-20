import type { ActiveTenantSource, DisabledRow } from "./blocks.ts";

/**
 * SQL expression templates the SQL modules and the access policies call.
 * `{permission}` is a text expression (a literal or a parameter), `{user}` a
 * uuid expression, `{tenant}` an expression of the tenant id type, `{role}` a
 * text expression and `{roles}` a `text[]` of the roles being assigned
 * (`array[{role}]` for one role, the whole set with
 * `blocks.memberships.options.roles.many`). `{scope}` is the scope's name
 * unquoted, so it can be part of a function name
 * (`app.ids_{scope}({permission})`); write `'{scope}'` to pass it as text.
 */
export interface AuthorizationFunctions {
  /**
   * The ids of the `{scope}` instances where the caller holds `{permission}`,
   * as a set: it is used as `select t.id::text from <template> as t(id)`.
   */
  readonly idsWith: string;
  /** Whether the caller holds `{permission}` platform-wide. */
  readonly isPlatform: string;
  /**
   * The ids of the `{scope}` instances where the caller could hold
   * `{permission}` on some row: `idsWith`, plus the instances where a grant on
   * a row (a share, a relation or a row condition) would give it, as a set.
   * `can_reach` answers with it, and the api-keys module checks a key's scopes
   * against `can_reach`, so a key can carry a permission its creator holds only
   * through shares. Without it `can_reach` answers as `can`.
   */
  readonly idsReaching?: string;
  /** `idsWith` for `{user}`, so `can_user` answers for another user. */
  readonly idsWithFor?: string;
  /** `isPlatform` for `{user}`. */
  readonly isPlatformFor?: string;
  /** The ids of the `{scope}` instances the caller is a member of, as a set. */
  readonly memberIds?: string;
  /**
   * `memberIds` for `{user}`, which the access token hook calls as
   * `supabase_auth_admin`.
   */
  readonly memberIdsFor?: string;
  /**
   * The team ids `{user}` belongs to, as a set of the team id type: it is used
   * as `select t.id from <template> as t(id)`. Under the provider model the
   * teams module's `team_ids_of()`, and the team sharing in `saved-views` and
   * `collections`, call it instead of reading `team_members`.
   */
  readonly teamIdsOf?: string;
  /**
   * Whether the caller may assign `{role}` (or every one of `{roles}`) in
   * `{tenant}`.
   */
  readonly canAssign?: string;
  /**
   * Whether `{user}` may assign `{role}` (or every one of `{roles}`) in
   * `{tenant}`.
   */
  readonly canAssignFor?: string;
  /**
   * Whether `{role}` is a role of `{tenant}`: a declared role, or a custom role
   * the tenant owns or shares. With `blocks.memberships.options.roles.many`, a
   * trigger on `membership_roles` refuses every other role on every write, so a
   * custom role of another tenant can't be stored. Runs as `postgres`.
   */
  readonly roleIn?: string;
  /**
   * The permission keys `{user}` holds in `{tenant}`, as a `text[]`. It fills
   * `member_permissions` and the `permissions` claim; without it both are
   * empty.
   */
  readonly permissionsFor?: string;
  /**
   * Whether the caller may approve the request `{subject}` (text) of kind
   * `{kind}` (a text literal: `'ai-tool'` with the tool name as `{subject}`,
   * `'support-session'` with the request id, or the app's own kind) in
   * `{tenant}`. `{requester}` is the uuid of the user who asked (the approval's
   * `requested_by`, the support admin, the chat's owner), or `null`; a provider
   * that resolves out-of-office covers reads it to refuse a cover by the
   * requester's own delegator. `{approvers}` is a jsonb value with the
   * approvers the request waits on now: the approvals block's current step
   * `approvers` with its `required` count, or `escalateTo` once escalated, and
   * `null` elsewhere. It replaces each module's own eligibility check; the
   * requester is refused before it runs. Without it a module falls back to its
   * default approver (the chat's owner, a platform permission).
   */
  readonly isApprover?: string;
  /**
   * The set form of `isApprover`: the requests the caller may approve, out of
   * `{requests}`, a jsonb array of `{ id, kind, subject, tenant, requester,
   * approvers }` objects (each value as `isApprover` receives it, `id` as
   * text). It is used as `select r.id from <template> as r(id)` and returns the
   * `id` of each request it allows, answering what `isApprover` answers for
   * each. The approvals block's `approval_eligible_ids_in` calls it once per
   * read instead of `isApprover` once per pending request. It needs
   * `isApprover`, which the single-request checks keep calling.
   */
  readonly isApproverMany?: string;
  /**
   * The user ids that hold `{permission}` on `{tenant}`, as a set: it is used
   * as `select u from <template> as t(u)`. A notification's `permission`
   * audience calls it. Without it, naming `permission` is refused.
   */
  readonly holdersOf?: string;
  /**
   * Whether the caller's session may write. No placeholders. Write functions
   * and write policies call it instead of the built-in act check.
   */
  readonly actorMayWrite?: string;
  /**
   * Whether the caller holds `{permission}` on the instance `{id}` (text) of
   * `{resource}` in `{tenant}`, at `{scope}`. A realtime topic that declares a
   * `permission` calls it for the instance in its topic name.
   */
  readonly permitted?: string;
  /**
   * The ids of the rows of `{resource}` the caller holds `{permission}` on, as
   * a set of text: it is used as `select r.id from <template> as r(id)`.
   * `{resource}` is a resource name as the provider spells it in SQL (such as
   * `file_node`), unquoted, so it can be part of a function name; `{ids}` is a
   * `text[]` of the candidate ids, which a provider may use to limit the work.
   * `can_subject` calls it for a
   * `config.recordTypes.<type>.permissions.<action>` entry with `rows`.
   */
  readonly rowsWith?: string;
  /**
   * `rowsWith` for `{user}`, so `can_subject_for` answers per-row grants for
   * another user. Without it those grants count for the caller only.
   */
  readonly rowsWithFor?: string;
  /**
   * The role `{user}` (a uuid) holds on the `{resource}` row `{id}` (text), as
   * text, or `null` without one. The provider decides what a role is and where
   * it comes from (a role table, a relation graph, a group sync); the block
   * keeps no grant rows of its own. `blocks.drive.options.roleFunctions.node: {
   * rows }` calls it, with `options.grants: "roles"`, for every node read,
   * share check and access list.
   */
  readonly roleOn?: string;
  /**
   * The records the caller may reach as a guest for `{action}` (`read`,
   * `comment` or `upload`), as a set of `(tenant text, subject_type text,
   * subject_id text)`: it is used as `select g.tenant, g.subject_type,
   * g.subject_id from <template> as g(tenant, subject_type, subject_id)`.
   * `ctx.scope.guest` calls it, so comments, attachments, invoices and bookings
   * let a provider's external users in (ADR 0070). With the `guests` block
   * installed its grants are added to these.
   */
  readonly portalSubjects?: string;
  /**
   * The parties the caller acts for as a guest, as a set of `(tenant text,
   * party_type text, party_id text)`. No placeholders. `ctx.scope.guestParty`
   * calls it for portal reads such as a customer's own invoices.
   */
  readonly portalParties?: string;
  /**
   * A no-argument function whose jsonb result is the signed-in user's
   * authorizer subject. `blocks.sessions.options.bootstrap` entries that set no
   * `subject` call it, so the bootstrap payload carries the subject and the
   * server seeds its authorizer from it. Write it as `schema.function`.
   */
  readonly subject?: string;
  /**
   * `subject` for one tenant: an expression of the authorizer subject (jsonb)
   * of the signed-in user restricted to `{tenant}` (text), for example
   * `authz.subject_for(auth.uid(), {tenant})`. The caller is the user, so there
   * is no `{user}`. The bootstrap call uses it when the page names a tenant, so
   * the payload never carries the other tenants' memberships. It must fail
   * closed: `null` for an unknown tenant, a tenant the user has no membership
   * in, and a null tenant. Without it the bootstrap call falls back to
   * `subject`.
   */
  readonly subjectForTenant?: string;
  /**
   * The caller's permissions as one jsonb value in the shape of
   * `CurrentUserPermissionsWire` (`apiVersion: 1`): lists of keys per tenant,
   * or the compact form (a key index and one bitset per tenant). `{tenant}` is
   * the page's tenant as a text expression, or `null` for every tenant the
   * caller belongs to. The sessions bootstrap wrapper calls it, so a page reads
   * its permissions in the query that checks the session; it never names a
   * provider function itself. The value must fail closed: an empty tenant list
   * for an unknown tenant. Without it the wrapper returns no permissions.
   */
  readonly bootstrapPermissions?: string;
  /**
   * The user ids that may decide the request `{id}` (a uuid expression) of kind
   * `{kind}` (a text literal: `'leave'`, `'expense'` or `'time-entry'`), as a
   * set of uuid: it is used as `select u from <template> as t(u)`. Out of
   * office covers, delegations and the manager chain belong in it. Leave,
   * expenses and time entries let a caller in the set decide the request when
   * the block sets no `options.decider`; the explicit option wins.
   * `{requester}` (the requester's user id, a uuid expression) and `{tenant}`
   * are also available, so a template can answer without reading the request. A
   * template that names none of `{id}`, `{requester}` and `{tenant}` is not
   * read.
   */
  readonly approverFor?: string;
  /**
   * The user ids the caller manages in `{tenant}` (the manager chain and
   * delegations included), as a set of uuid: it is used as `select u from
   * <template> as t(u)`. `{tenant}` is optional: a template that leaves it out
   * returns the users the caller manages in every tenant. Leave, expenses and
   * time entries count a caller who manages the requester as their manager when
   * they read or list requests.
   */
  readonly managedUsers?: string;
  /**
   * Whether the caller holds `{permission}` in `{tenant}` (an expression of the
   * tenant id type, usually a column), as a boolean expression. The `@bsb
   * access` table tag puts it into the policies it renders, so write it for a
   * policy: no per-row lookups when the provider can answer from a set. Without
   * it the tag renders `{tenant} = any(array(select
   * better_supabase.tenant_ids_with({permission})))`, which the provider's
   * `idsWith` already answers (ADRs 0637 and 1301).
   */
  readonly canIn?: string;
  /**
   * The ids of the tenants on the plan `{plan}` (a text literal, such as
   * `'pro'`), as a set of the tenant id type: it is used as `select t.id from
   * <template> as t(id)`. A provider that compiles plan-limited grants answers
   * with the same set its policies use. `@bsb access` tags with `plan=<name>`
   * and entities that declare a `plan` render `tenant = any(array(select t.id
   * from <template> as t(id)))`, so a block's policies and its hidden methods
   * use one gate. Without it a `plan=` tag is refused and `plan` gates
   * nothing.
   */
  readonly tenantsWithPlan?: string;
}

/** One scope the provider decides permissions in, such as `organization`. */
export interface AuthorizationScope {
  /** Lower case letters, digits and `_`, starting with a letter. */
  readonly name: string;
  /**
   * The Postgres type of the scope's ids: `uuid`, `text`, `bigint` or
   * `integer`.
   */
  readonly idType?: string;
  /** The scope this one sits in; the root scope has none. */
  readonly parent?: string;
}

/** A function the templates call, which must exist and be executable by `role`. */
export interface AuthorizationRequirement {
  /** `schema.name`. */
  readonly function: string;
  /** The argument types, such as `text` or `uuid, text`. */
  readonly args?: string;
  readonly role: string;
}

/** A permission key the provider defines. */
export interface AuthorizationPermission<Key extends string = string> {
  readonly key: Key;
  /**
   * `true` when the SQL functions answer for the key completely. A key with row
   * conditions they don't check is `false`, and policies refuse it. Unset means
   * unknown, which counts as `false`.
   */
  readonly sqlComplete?: boolean;
  /** The scopes it can be granted at. */
  readonly scopes?: readonly string[];
  /**
   * The levels it can be granted at (`own`, `team`, `all`). A level key is
   * `<permission>@<level>` (`file.read@team`); a key without a level means the
   * whole tenant. Use `permissionLevelKey` and `splitPermissionLevel`.
   */
  readonly levels?: readonly string[];
}

/**
 * What an operation changes: `read` and `write` records, `delete` them, call
 * something `external`, `pay` (move money), `publish` to people outside the
 * app, or change `access` (roles, grants, sharing).
 */
export type OperationEffect =
  | "read"
  | "write"
  | "delete"
  | "external"
  | "pay"
  | "publish"
  | "access";

/**
 * The effects that make an agent's tool call wait for a human: destructive,
 * outward and money-moving ones, and access changes.
 */
const APPROVAL_EFFECTS: ReadonlySet<string> = new Set<OperationEffect>([
  "delete",
  "external",
  "pay",
  "publish",
  "access",
]);

/** Whether an operation with these effects needs a human's approval. */
export function effectsNeedApproval(
  effects: readonly string[] | undefined,
): boolean {
  return effects?.some((effect) => APPROVAL_EFFECTS.has(effect)) ?? false;
}

/**
 * One named operation: what workflow builder nodes, MCP tools, AI tools and
 * inbox commands with that name need. The provider supplies the table;
 * `blocks.<module>.permissions` still renames a module's own keys.
 */
export interface AuthorizationOperation<Key extends string = string> {
  /** The permission key the operation needs. */
  readonly permission: Key;
  readonly meta?: {
    /** `low`, `medium` or `high`; a `high` operation can ask for approval. */
    readonly risk?: "low" | "medium" | "high";
    /**
     * What it changes. An agent's call to an operation with `delete`,
     * `external`, `pay`, `publish` or `access` waits for the user's approval
     * (`APPROVAL_EFFECTS`).
     */
    readonly effects?: readonly OperationEffect[];
    readonly title?: string;
  };
  /**
   * The approval floor of an operation named `<subjectType>:<action>` (for
   * example `quote:send`; `*` covers every subject type or action): the steps a
   * request needs before it runs. `blocks.approvals.options.policies` entries
   * win, and a subject type without either has no floor.
   */
  readonly approval?: AuthorizationApproval;
}

/**
 * The approval an operation or a subject type needs, as the approvals block
 * reads it.
 */
export interface AuthorizationApproval {
  readonly steps: readonly Readonly<Record<string, unknown>>[];
  readonly mode?: "sequential" | "parallel";
  readonly effects?: readonly string[];
}

/**
 * The permission keys a provider maps to the actions of a block instance, a
 * record type, a bucket or a realtime topic. Each map is keyed by the instance,
 * type, bucket or topic, then by action. A key resolves most specific first:
 *
 * 1. The key the app writes in its own config, on the record type
 *    (`recordTypes.<type>.permissions`) or on the block
 *    (`blocks.<name>.permissions`);
 * 2. `recordTypes.<type>.<action>` here;
 * 3. `blocks.<name>.<action>` here;
 * 4. The key the block derives.
 *
 * For a record type a block registers, (2) beats (3): a provider can key one of
 * the block's record types apart from the block action.
 */
export interface AuthorizationActionKeys<Key extends string = string> {
  readonly blocks?: Readonly<Record<string, Readonly<Record<string, Key>>>>;
  readonly recordTypes?: Readonly<
    Record<string, Readonly<Record<string, Key>>>
  >;
  readonly buckets?: Readonly<Record<string, Readonly<Record<string, Key>>>>;
  readonly topics?: Readonly<Record<string, Readonly<Record<string, Key>>>>;
}

/** A table of memberships the provider reads. */
export interface AuthorizationMembership {
  /** `schema.table`. */
  readonly table: string;
  readonly userColumn: string;
  /**
   * The column of `table` that holds the auth user id, when `userColumn` is
   * another key (a profile id). The derived `memberIds` and `memberIdsFor`
   * templates match it against `auth.uid()` instead of `userColumn`.
   */
  readonly userKey?: string;
  /** The scope column, or the scope every row is in. */
  readonly scope: { readonly column: string } | { readonly value: string };
  readonly idColumn: string;
  /**
   * `schema.table` of the membership's role set, one row per `(scope id, user,
   * role)`, when a member can hold several roles. better-supabase's own is
   * `better_supabase.membership_roles`
   * (`blocks.memberships.options.roles.many`).
   */
  readonly rolesTable?: string;
  /**
   * The column that holds the time a member was disabled. A
   * `blocks.memberships` mapping without `columns.memberships.disabledAt`
   * defaults to it, so disabled members stop counting.
   */
  readonly disabledAt?: string;
}

/** A membership table whose role column points into a roles table. */
export interface AuthorizationRoleSource {
  /** `schema.table` of the memberships. */
  readonly table: string;
  readonly role: {
    readonly column: string;
    readonly through: {
      /** `schema.table` of the roles. */
      readonly table: string;
      readonly id: string;
      readonly column: string;
      /** The roles' tenant column, for tenant custom roles. */
      readonly tenant?: string;
      /** A condition on the roles row `{row}` that holds for these roles only. */
      readonly where?: string;
    };
  };
}

/**
 * The table of platform role assignments, with who may assign which role.
 * `blocks.invitations.options.platformRoles` defaults to it.
 */
export interface AuthorizationPlatformRoles {
  /** `schema.table` of the assignments. */
  readonly table: string;
  /** The user column. */
  readonly user: string;
  /** The role column. */
  readonly role: string;
  /** The roles table the role column points into. */
  readonly through?: {
    readonly table: string;
    readonly id: string;
    readonly column: string;
    /** A condition on `{row}` that holds for platform roles only. */
    readonly where?: string;
  };
  /** `{user}` and `{role}`: whether the caller may assign the role. */
  readonly canAssign?: string;
  /** `canAssign` for `{user}`. */
  readonly canAssignFor?: string;
}

/**
 * A user the access matrix signs in as, with the permission keys the provider
 * says that user holds in the tenant.
 */
export interface AuthorizationPersona<Key extends string = string> {
  /** Lower case letters, digits and `_`; the matrix file is named after it. */
  readonly name: string;
  /**
   * SQL that creates the persona's memberships and roles. `{user}` is its uuid
   * and `{tenant}` the tenant id.
   */
  readonly setup: string;
  readonly claims?: Readonly<Record<string, unknown>>;
  /** The keys the persona holds in the tenant; every other key is denied. */
  readonly permissions: readonly Key[];
}

/** A role the provider's fixture seeds, which `personas: 'roles'` signs in as. */
export interface AuthorizationFixtureRole<Key extends string = string> {
  /** The role's name; the persona is named after it (lower case, digits, `_`). */
  readonly name: string;
  /**
   * SQL that creates a member with the role; `{user}` and `{tenant}` as in a
   * persona.
   */
  readonly setup: string;
  readonly permissions: readonly Key[];
  readonly claims?: Readonly<Record<string, unknown>>;
}

/**
 * The personas the access matrix signs in as: `personas` as listed, or one per
 * `fixtureRoles` entry for `"roles"`.
 */
export function resolvePersonas<Key extends string>(
  provider: Pick<AuthorizationProvider<Key>, "personas" | "fixtureRoles">,
): readonly AuthorizationPersona<Key>[] {
  if (provider.personas === "roles") {
    return (provider.fixtureRoles ?? []).map((role) => ({
      name: role.name,
      setup: role.setup,
      permissions: role.permissions,
      ...(role.claims === undefined ? {} : { claims: role.claims }),
    }));
  }

  return provider.personas ?? [];
}

/** The separator of a level key: `file.read@team`. */
export const PERMISSION_LEVEL_SEPARATOR = "@";

/** `<permission>@<level>`, or the bare key for a null level (the whole tenant). */
export function permissionLevelKey(
  permission: string,
  level: string | null | undefined,
): string {
  return level === null || level === undefined || level === ""
    ? permission
    : `${permission}${PERMISSION_LEVEL_SEPARATOR}${level}`;
}

/**
 * A key split into its permission and level; the level is `null` for a bare
 * key.
 */
export function splitPermissionLevel(key: string): {
  readonly permission: string;
  readonly level: string | null;
} {
  const at = key.lastIndexOf(PERMISSION_LEVEL_SEPARATOR);

  return at <= 0 || at === key.length - 1
    ? { permission: key, level: null }
    : { permission: key.slice(0, at), level: key.slice(at + 1) };
}

/** The access token hook the provider generates. */
export interface AuthorizationTokenHook {
  /** `schema.name`. */
  readonly function: string;
  /** The claim it writes the active tenant id to. */
  readonly tenantClaim?: string;
  /**
   * Where it reads the active organization from: the `auth.tenant.claim` key in
   * `app_metadata` (`"claim"`), a profile column, or the request (`"resolver"`:
   * the tenant the server resolved and sent as `bsb-tenant`, also the default
   * of `blocks.permissions.activeTenant`). Doctor BS409 warns when
   * `switch_organization` writes it somewhere else
   * (`blocks.permissions.activeTenant`); a provider that states `"resolver"`
   * needs no config entry.
   */
  readonly activeOrganizationFrom?: ActiveTenantSource;
  /**
   * Claims it writes itself, which a second writer would contradict. With
   * `permissions` here, better-supabase's hook template leaves the claim to
   * it.
   */
  readonly ownedClaims: readonly string[];
  /**
   * The claim it sets to `true` when it left permission keys out of the
   * `permissions` claim. Readers (`permissionsOf`, `isTruncated`,
   * `permissionsAuthorizer`) then ask the database. Defaults to
   * `budget.truncatedClaim`, then `<permissions claim>_truncated`.
   */
  readonly truncatedClaim?: string;
  /**
   * The claim it sets to `true` when `team_ids` is not the user's whole list.
   * Teams have their own slice, so a truncated `permissions` claim says nothing
   * about them. Defaults to `team_ids_truncated`.
   */
  readonly teamIdsTruncatedClaim?: string;
  /**
   * Claims it fills from other functions, such as `features` from
   * `better_supabase.feature_claims`.
   */
  readonly registeredClaims?: readonly {
    readonly name: string;
    /** `schema.name`. */
    readonly function: string;
  }[];
  /** A byte budget over some claims, which doctor `--as` measures (BS405). */
  readonly budget?: {
    readonly claims: readonly string[];
    readonly bytes: number;
    /**
     * A claim the hook sets to `true` when it dropped entries to stay within
     * the budget.
     */
    readonly truncatedClaim?: string;
  };
  /**
   * Comment lines the provider's generated files contain, so doctor recognises
   * them.
   */
  readonly markers?: {
    /** In the file that defines the hook. */
    readonly hook?: string;
    /** In the migration that grants the hook's functions. */
    readonly grants?: string;
  };
  /** The command that writes the hook's grants, for BS404. */
  readonly grantsCommand?: string;
}

/** Where a provider keeps the authorization versions. */
export interface AuthorizationVersions {
  /**
   * `schema.name` of a `(uuid) returns bigint` function: the user's current
   * version, 0 before the first change. It may be closed to client roles;
   * better-supabase calls it from a security definer function.
   */
  readonly function: string;
  /**
   * SQL expression that bumps the version for `{users}` (a `uuid[]`). Called
   * after a partner membership or tenant assignment changes. Absent means
   * `better_supabase.bump_authz_versions` when the sessions module is
   * installed.
   */
  readonly bump?: string;
}

/** One entry of `AuthorizationProvider.tables`. */
export interface AuthorizationTableShare<Key extends string = string> {
  readonly share: "tenant" | "row";
  /** The keys the table's select policy checks in the tenant. */
  readonly permissions: readonly Key[];
}

/**
 * Tables and functions the app shares per tenant, beside the authorization
 * provider's `tables` and `sharedFunctions`. An entry the provider already
 * declares with the same `share` and `permissions` is a restated default.
 */
export interface SharesConfig<Key extends string = string> {
  readonly tables?: Readonly<Record<string, AuthorizationTableShare<Key>>>;
  readonly functions?: Readonly<
    Record<string, AuthorizationFunctionShare<Key>>
  >;
}

/** One entry of `AuthorizationProvider.sharedFunctions`. */
export interface AuthorizationFunctionShare<Key extends string = string> {
  /**
   * Every table the function reads (`orders` or `public.orders`). Each one must
   * be a `tenant` entry of `tables`.
   */
  readonly tables: readonly string[];
  /** The keys the select policies of those reads check in the tenant. */
  readonly permissions: readonly Key[];
}

/** One entry of `AuthorizationProvider.permissionFilters`. */
export interface AuthorizationPermissionFilter {
  /**
   * The zero-based position of the argument that holds the permission key: a
   * string literal, or an array literal of string literals (`array['a', 'b']`
   * or `'{a,b}'::text[]`) for a helper that takes several keys.
   */
  readonly keyArgument: number;
  /**
   * The zero-based position of the argument that holds the tenant id, for a
   * helper that takes the tenant instead of reading it from the token. Doctor
   * BS430 then accepts the call only when that argument is the shared
   * function's own tenant parameter: the parameter named after the tenant
   * column (`p_organization_id`, `_organization_id` or `organization_id`).
   */
  readonly tenantArgument?: number;
}

/**
 * One entry of `AuthorizationProvider.fieldWrites`: the provider refuses a
 * write to a column the caller may not write, in the database. A block that
 * would guard the same columns itself skips its own check for such a table.
 */
export interface AuthorizationFieldWrite {
  /**
   * The columns the provider guards, as the table spells them. Without it the
   * provider guards every column but the key.
   */
  readonly columns?: readonly string[];
  /**
   * The `hint` of the `42501` error the provider raises, which repositories map
   * to `forbidden`. Default `field-not-writable`.
   */
  readonly hint?: string;
}

/**
 * One entry of `AuthorizationProvider.fieldViews`: the masked read view of a
 * table, and the column of it that carries the caller's per-field decisions.
 */
export interface AuthorizationFieldView {
  /** `schema.view`: the view reads of the table go through. */
  readonly view: string;
  /**
   * The `jsonb` column of the view that holds the caller's decisions for the
   * row, as `{ "<column>": { "read": boolean, "write": boolean } }` keyed by
   * database column name. Rows then carry it as `fields` (`RowFields`).
   * Populate this only when the view actually defines that column; omit it when
   * the view has no decisions column so reads do not select a nonexistent
   * column. Default: none.
   */
  readonly fieldsColumn?: string;
}

/**
 * The caller's decisions for the fields of one row, as the provider's `pick`
 * returns them: which columns the caller may read and which they may write. A
 * column the map does not list is neither readable nor writable. Present on a
 * row as `fields` only when the provider's `fieldViews` entry names a
 * `fieldsColumn`; generated UIs hide or disable inputs with it.
 */
export type RowFields = Readonly<
  Record<string, { readonly read: boolean; readonly write: boolean }>
>;

/**
 * One entry of `AuthorizationProvider.readLogged`: reads of the table go
 * through a `security definer` function that checks the grant, requires a
 * purpose and writes one audit row per returned record.
 */
export interface AuthorizationReadLogged<Key extends string = string> {
  /** `schema.name` of the function. It is called with `rpc()` (POST). */
  readonly function: string;
  /** The permission key the function checks. */
  readonly permission: Key;
  /**
   * The argument names. Defaults: `p_permission`, `p_ids`, `p_purpose`. `ids`
   * is a `text[]` of primary key values.
   */
  readonly args?: {
    readonly permission?: string;
    readonly ids?: string;
    readonly purpose?: string;
  };
  /**
   * The `hint` of the `42501` error for a purpose the function refuses. Default
   * `purpose`.
   */
  readonly purposeHint?: string;
}

/** One entry of `AuthorizationProvider.tenantIdSets`. */
export interface AuthorizationTenantIdSet {
  /** The SQL argument types, as `requires` writes them (`text`). */
  readonly args: string;
  /** The type of the tenant ids it returns, such as `uuid`. */
  readonly idType: string;
}

/**
 * An authorization system the SQL modules, the policies and doctor delegate to.
 * It is plain data, usually built from the provider's own output files.
 */
export interface AuthorizationProvider<Key extends string = string> {
  readonly apiVersion: 1;
  /** The provider's name, for messages. */
  readonly name: string;
  readonly scopes: readonly AuthorizationScope[];
  /** The scope tenants are. */
  readonly tenantScope: string;
  readonly functions: AuthorizationFunctions;
  readonly requires?: readonly AuthorizationRequirement[];
  readonly permissions?: readonly AuthorizationPermission<Key>[];
  /**
   * Operations by name (`workflow.node.http`, `mcp.tool.search_posts`,
   * `ai.tool.send_email`, `inbox.command.assign`). A module looks an operation
   * up here first and uses its own default permission otherwise.
   */
  readonly operations?: Readonly<Record<string, AuthorizationOperation<Key>>>;
  /**
   * The permission keys the provider gives the actions of blocks, record types,
   * buckets and topics, so the config does not repeat them.
   */
  readonly actionKeys?: AuthorizationActionKeys<Key>;
  /**
   * A command that runs the provider's own doctor, for example `["pnpm",
   * "exec", "provider", "doctor", "--json"]`. `better-supabase doctor` runs it
   * in the project root (or in `cwd`, resolved relative to the project root)
   * and reads `{ findings: [{ code, severity?, title?, message, target?, help?
   * }] }` from its output. Its findings join the report as BS705 and the
   * baseline. A command that runs longer than `timeoutMs` (60000 by default) is
   * stopped and reported as a BS705 finding.
   */
  readonly doctor?: {
    readonly command: readonly string[];
    readonly cwd?: string;
    readonly timeoutMs?: number;
  };
  readonly memberships?: readonly AuthorizationMembership[];
  /** Rows that say whether a user or a tenant is active. */
  readonly suspension?: {
    /**
     * A column (`schema.table.column`) or an active row. A column is matched on
     * `userKey`.
     */
    readonly user?: string | DisabledRow;
    readonly tenant?: DisabledRow;
    /**
     * The column of the user table that holds the auth user id, when `user` is
     * a column name. Becomes `blocks.permissions.disabled.userKey` only when
     * the provider's `user` is the one in use.
     */
    readonly userKey?: string;
  };
  readonly roleSources?: readonly AuthorizationRoleSource[];
  /** Where platform roles are assigned, and who may assign them. */
  readonly platformRoles?: AuthorizationPlatformRoles;
  /** Users the access matrix signs in as, one pgTAP file each. */
  readonly personas?: readonly AuthorizationPersona<Key>[] | "roles";
  /**
   * The roles the provider's fixture seeds, one persona each when `personas` is
   * `"roles"`. `setup` is the same SQL a persona carries.
   */
  readonly fixtureRoles?: readonly AuthorizationFixtureRole<Key>[];
  /** `schema.table.column` of every column that decides access (BS213). */
  readonly decidingColumns?: readonly string[];
  readonly tokenHook?: AuthorizationTokenHook;
  /**
   * The provider keeps each user's authorization version (the `authz_ver`
   * claim). `blocks.sessions.options.authzVersions` then creates no version
   * table of its own: `better_supabase.caller_authz_version()` and the
   * bootstrap wrappers read this function. The provider also broadcasts `{
   * user_id, version }` as `changed` on `authz:<uid>` and ships the
   * `realtime.messages` policy that lets the user receive it.
   */
  readonly versions?: AuthorizationVersions;
  /** What a delegated token (an OAuth client or agent) may use. */
  readonly delegation?: {
    /**
     * OAuth scope to the permission keys it grants (RFC 9396 details stay with
     * the app). `blocks.permissions.scopes` is merged over it.
     */
    readonly scopes?: Readonly<Record<string, readonly string[]>>;
    /**
     * Permission keys no delegated token or API key gets, whatever its scopes:
     * only a signed-in user's own session holds them. Merged with
     * `blocks.permissions.interactiveOnly`.
     */
    readonly interactiveOnly?: readonly string[];
    /**
     * The OAuth scopes each client may use, by `client_id`: a list, or `true`
     * for every scope. `'*'` covers a client the map does not name. A scope its
     * client may not use grants nothing, as if the token did not carry it.
     * Without an entry for a client and without `'*'`, a client may use the
     * scopes `scopes` maps (every scope when `scopes` maps none), so a raw
     * per-permission scope grants nothing to a client the app didn't list.
     * Tokens without a `client_id` are not filtered.
     * `blocks.permissions.clients` is merged over it.
     */
    readonly clients?: Readonly<Record<string, true | readonly string[]>>;
  };
  /**
   * Which wildcard grants `permission_matches` honours: `all` (the default)
   * lets `*` grant every key and `prefix.*` every key under the prefix,
   * `prefix` only the second, and `none` an exact key. A provider whose grants
   * never hold a wildcard sets `none`, so a stray `*` row can't widen access.
   */
  readonly wildcards?: "all" | "prefix" | "none";
  /**
   * Who reads the same rows of a table, by table name (`orders` or
   * `public.orders`). `tenant` means every caller who holds `permissions` in a
   * tenant reads the same rows, so `bsb.durableCached` and `bsb.remote` with
   * `share: "tenant"` may share one entry between them. `row` means the select
   * policy also filters by row, so no entry is shared. `gen` copies it into the
   * generated table metadata, and doctor BS428 checks it against the policies.
   */
  readonly tables?: Readonly<Record<string, AuthorizationTableShare<Key>>>;
  /**
   * Functions a `share: "tenant"` fill may call, by name (`page_payload` or
   * `api.page_payload`), with the tables they read and the permissions those
   * reads check. A function's result then depends only on the rows RLS shows
   * the caller in those tables, so one entry serves every holder of the
   * permissions in the tenant. `gen` copies it into the generated metadata.
   * Doctor BS430 checks that each function is `security invoker`, `language
   * sql` and not volatile, reads only those tables, never reads the caller
   * (`current_user`, `session_user`, `current_setting`, `auth.*`), and calls
   * only functions that pass the same check: one `sharedFunctions` lists, a
   * `better_supabase` helper that passes on its own, or a `permissionFilters`
   * helper with a literal key that `permissions` lists.
   */
  readonly sharedFunctions?: Readonly<
    Record<string, AuthorizationFunctionShare<Key>>
  >;
  /**
   * The provider's SQL helpers that return the ids a permission grants the
   * caller in the current tenant (`app_auth.allowed_org_ids(key)`), by
   * `schema.name`. Such a call filters the way the select policy of a `tenant`
   * table does, so a `sharedFunctions` function may make it when the key is a
   * string literal that its entry's `permissions` lists: the key is then part
   * of the share key. The helper must depend only on the caller's grants for
   * that key in the tenant (ADR 1228).
   */
  readonly permissionFilters?: Readonly<
    Record<string, AuthorizationPermissionFilter>
  >;
  /**
   * The provider's SQL helpers that return every tenant id where the caller
   * holds a permission key (`authz.tenant_ids_with(key)`), by `schema.name`. A
   * write policy that compares the tenant column with one, as `tenant_col in
   * (select helper('<key>'))` or `tenant_col = any(array(select
   * helper('<key>')))`, pins the column to a tenant the caller acts in, so
   * doctor BS213 does not report the column. Nothing else reads this field:
   * such a helper spans the caller's tenants, so it is never a filter a `share:
   * "tenant"` fill may call (BS430) and never pins a shared table (BS428).
   * Declare a helper that depends only on the active tenant under
   * `permissionFilters` instead.
   */
  readonly tenantIdSets?: Readonly<Record<string, AuthorizationTenantIdSet>>;
  /**
   * Tables whose writes the provider guards per field, by table name (`orders`
   * or `public.orders`). Blocks skip their own duplicate column guards for such
   * a table (`ctx.fieldWrites(table)`).
   */
  readonly fieldWrites?: Readonly<Record<string, AuthorizationFieldWrite>>;
  /**
   * The masked read views, by table name. The `providerReads` plugin reads such
   * a table through its view and puts the caller's decisions on each row as
   * `fields`.
   */
  readonly fieldViews?: Readonly<Record<string, AuthorizationFieldView>>;
  /**
   * Logged resources, by table name. The provider writes no plain select policy
   * for them; the `providerReads` plugin sends their reads through the entry's
   * function with `rpc()`, with the purpose of the request context. A
   * `subjects` record type on the same table does not also log the read
   * (`auditReads` has no effect there).
   */
  readonly readLogged?: Readonly<Record<string, AuthorizationReadLogged<Key>>>;
  /** What the provider found wrong while building this, for doctor. */
  readonly problems?: readonly string[];
}

/**
 * The error for a provider built for another API version, or `undefined` for
 * version 1.
 */
export function providerApiProblem(provider: {
  readonly name?: unknown;
  readonly apiVersion?: unknown;
}): string | undefined {
  const version = provider.apiVersion;

  if (version === 1) {
    return undefined;
  }

  const name = typeof provider.name === "string" ? provider.name : "provider";

  return `authorization "${name}" targets authorization provider API ${String(version)}; this better-supabase supports 1. Upgrade better-supabase or use a release of the provider for API 1.`;
}
