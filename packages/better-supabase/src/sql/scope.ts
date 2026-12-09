import type { BlockScope } from "../config/blocks.ts";
import type { GuestAction } from "../core/guest-actions.ts";
import type { BlockSqlIdType } from "./context.ts";

export { GUEST_ACTIONS, type GuestAction } from "../core/guest-actions.ts";

/**
 * How a module checks who may reach a row, for the block's scope. Modules call
 * these instead of naming the access contract (`can`, `tenant_ids_with`,
 * `is_platform`) or the tenant module's helpers, so the same module runs per
 * tenant, per user or in one shared space. In `tenant` scope each one renders
 * the access contract call it replaces.
 */
export interface BlockSqlScope {
  readonly kind: BlockScope;
  /**
   * The type of a scope id: the tenant id type, or `uuid` (a user id) in `user`
   * scope.
   */
  readonly idType: BlockSqlIdType;
  /**
   * The type of a managed table's scope column: `<idType> not null` per tenant,
   * nullable outside it (`uuid default auth.uid()` per user).
   */
  column(): string;
  /** True when the caller holds `permission` (a SQL expression) in scope `id`. */
  can(id: string, permission: string): string;
  /** True when `user` (a uuid expression) holds `permission` in scope `id`. */
  canUser(user: string, id: string, permission: string): string;
  /**
   * PL/pgSQL that sets the scope id parameter `param` for the scope: the
   * caller's id per user (the service role keeps what it passes), null in the
   * shared space. Empty per tenant.
   */
  bind(param: string): string;
  /**
   * A scope id argument as an expression: as passed per tenant, the caller's id
   * when it is null per user, null in the shared space.
   */
  value(param: string): string;
  /**
   * A set-returning call of the scope ids the caller holds `permission` in,
   * usable as `select ...`, `x = any(array(select ...))` and `from ... x`. In a
   * policy, write `x = any(array(select ...))`: `x in (select ...)` can't use
   * an index on `x` (ADR 1301).
   */
  ids(permission: string): string;
  /** A row policy check: `column` is a scope the caller holds `permission` in. */
  check(column: string, permission: string): string;
  /** `a = b` for scope ids, null-safe in `none` scope where they are null. */
  eq(a: string, b: string): string;
  /**
   * `is_platform(permission)`: whether the caller is platform staff holding
   * `permission`. `false` outside `tenant` scope without the access module.
   */
  platform(permission: string): string;
  /** A set-returning call of the tenants the caller is a member of. */
  members(): string;
  /**
   * True when the caller holds a guest grant for `action` on record `type`/`id`
   * in tenant `tenant` (ADR 0070). A guest is not a member, so `can` stays
   * false for them. `false` without the `guests` module and without a provider
   * that answers for guests, and outside `tenant` scope.
   */
  guest(tenant: string, type: string, id: string, action: GuestAction): string;
  /**
   * True when the caller is a guest of tenant `tenant` who represents the party
   * `type`/`id`, such as the customer an invoice is addressed to. `false` where
   * `guest` is.
   */
  guestParty(tenant: string, type: string, id: string): string;
  /**
   * True when the caller holds a live internal share of at least `level` on
   * record `type`/`id` in tenant `tenant` (`record_shares`). For function
   * bodies; policies are added by the `record-shares` module. `false` without
   * it, and outside `tenant` scope.
   */
  shared(
    tenant: string,
    type: string,
    id: string,
    level: "read" | "write",
  ): string;
  /**
   * A row policy check for a block's own read policy: `id` (a column of
   * `idType`) is a record of `type` the caller holds a live share on. Folding
   * it into that policy keeps one permissive policy per table. `false` without
   * the `record-shares` module.
   */
  sharedRows(id: string, idType: string, type: string): string;
}

export interface BlockSqlScopeSource {
  readonly kind: BlockScope;
  readonly idType: BlockSqlIdType;
  /**
   * Whether the `access` module is installed, for `platform` outside `tenant`
   * scope.
   */
  readonly access: boolean;
  /** The tenant module's `member_organization_ids`, as named for the layout. */
  readonly members: () => string;
  /**
   * Whether `portal_subjects` and `portal_parties` exist: the `guests` module
   * is installed, or the authorization provider answers for guests.
   */
  readonly guests?: boolean;
  /** Whether `record_shared` exists: the `record-shares` module is installed. */
  readonly shares?: boolean;
}

const CALLER = "(select auth.uid())";

// An anonymous sign-in is a signed-in user to Postgres; the `none` scope is for
// accounts that signed up (ADR 0104).
const SIGNED_IN = `(${CALLER} is not null and coalesce((select auth.jwt()) ->> 'is_anonymous', 'false') <> 'true')`;

export function moduleScope(source: BlockSqlScopeSource): BlockSqlScope {
  const { kind, idType } = source;
  const guests = kind === "tenant" && source.guests === true;

  // The row form lets Postgres hash the set once per statement (a hashed
  // SubPlan), so a policy doesn't call the function per row. A row value can't
  // be an index condition either way, so this stays an `in`.
  const guest = (
    tenant: string,
    type: string,
    id: string,
    action: GuestAction,
  ): string =>
    guests
      ? `((${tenant})::text, (${type})::text, (${id})::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('${action}') g)`
      : "false";

  const shares = kind === "tenant" && source.shares === true;

  const shared = (
    tenant: string,
    type: string,
    id: string,
    level: "read" | "write",
  ): string =>
    shares
      ? `better_supabase.record_shared((${tenant})::text, ${type}, (${id})::text, '${level}')`
      : "false";

  const sharedRows = (id: string, idType: string, type: string): string =>
    shares
      ? `${id} = any(array(select r::${idType} from better_supabase.shared_record_ids(${type}, 'read') r))`
      : "false";

  const guestParty = (tenant: string, type: string, id: string): string =>
    guests
      ? `((${tenant})::text, (${type})::text, (${id})::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)`
      : "false";

  // The sub-select lets Postgres run the call once per statement (an
  // initPlan) when a policy uses it, instead of once per row.
  const platform = (permission: string): string =>
    kind === "tenant" || source.access
      ? `(select coalesce(better_supabase.is_platform(${permission}), false))`
      : "false";

  switch (kind) {
    case "tenant": {
      return {
        kind,
        idType,
        column: () => `${idType} not null`,
        can: (id, permission) =>
          `coalesce(better_supabase.can('tenant', ${id}, ${permission}), false)`,
        canUser: (user, id, permission) =>
          `coalesce(better_supabase.can_user(${user}, 'tenant', ${id}, ${permission}), false)`,
        bind: () => "",
        value: (param) => param,
        ids: (permission) => `better_supabase.tenant_ids_with(${permission})`,
        // An InitPlan whose array is an index condition on the column; `in
        // (select ...)` would stay a hashed SubPlan that filters every row the
        // scan reads (ADR 1301).
        check: (column, permission) =>
          `${column} = any(array(select better_supabase.tenant_ids_with(${permission})))`,
        eq: (a, b) => `${a} = ${b}`,
        platform,
        members: () => `${source.members()}()`,
        guest,
        guestParty,
        shared,
        sharedRows,
      };
    }

    case "user": {
      return {
        kind,
        idType,
        column: () => "uuid default auth.uid()",
        can: (id) => `coalesce(${id} = ${CALLER}, false)`,
        canUser: (user, id) => `coalesce(${id} = ${user}, false)`,
        bind: (param) =>
          `if auth.role() is distinct from 'service_role' then\n    ${param} := ${CALLER};\n  end if;\n  `,
        value: (param) => `coalesce(${param}, ${CALLER})`,
        ids: () => `unnest(array[${CALLER}])`,
        check: (column) => `${column} = ${CALLER}`,
        eq: (a, b) => `${a} = ${b}`,
        platform,
        members: () => `unnest(array[${CALLER}])`,
        guest,
        guestParty,
        shared,
        sharedRows,
      };
    }

    case "none": {
      const none = `unnest(case when ${CALLER} is null then '{}'::${idType}[] else array[null::${idType}] end)`;

      return {
        kind,
        idType,
        column: () => idType,
        can: () => SIGNED_IN,
        canUser: (user) => `(${user} is not null)`,
        bind: (param) => `${param} := null;\n  `,
        value: () => `null::${idType}`,
        ids: () => none,
        check: () => SIGNED_IN,
        eq: (a, b) => `${a} is not distinct from ${b}`,
        platform,
        members: () => none,
        guest,
        guestParty,
        shared,
        sharedRows,
      };
    }

    default: {
      const never: never = kind;
      throw new TypeError(`Unknown scope "${String(never)}"`);
    }
  }
}

/**
 * ` or <shared>` for a `scope.shared(...)` check, or nothing when it renders
 * `false`, so a layout without record shares keeps its SQL as it was.
 */
export function orShared(shared: string): string {
  return shared === "false" ? "" : ` or ${shared}`;
}
