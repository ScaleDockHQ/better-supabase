import type { BlockSqlScope } from "./scope.ts";

/** The `auth.role()` service-caller test; see `RecordGuardOptions.service`. */
export const AUTH_ROLE_SERVICE = "auth.role() = 'service_role'";

/**
 * The checks a function runs on a record it loaded by id, after the record's
 * organization is loaded into `tenant`. A caller who can't read that
 * organization gets `missing`, the very SQL the function runs for an id that
 * doesn't exist, so no call tells a caller that an id exists in another
 * organization. A reader without `write` then gets `forbidden`, which tells
 * them nothing new.
 */
export interface RecordGuardOptions {
  readonly scope: BlockSqlScope;
  /** The loaded record's organization, a SQL expression such as `v_tenant`. */
  readonly tenant: string;
  /**
   * The permission that lets a caller see the record, or, for a block whose
   * read path checks something else such as membership, that check as a SQL
   * boolean expression of the organization (`{ test }`).
   */
  readonly read: string | { readonly test: (tenant: string) => string };
  /**
   * The permission the function needs. Leave it out, or pass `read` again, for
   * a function that only reads the record.
   */
  readonly write?: string | undefined;
  /**
   * The PL/pgSQL the function runs for an id that doesn't exist: a `raise` with
   * the block's not-found hint, or a `return`.
   */
  readonly missing: string;
  /** The PL/pgSQL that refuses a reader without `write`, a `raise`. */
  readonly forbidden: string;
  /**
   * The block's service-caller test, a SQL boolean expression. With
   * `AUTH_ROLE_SERVICE`, a direct `postgres` connection without JWT claims
   * fails it, where `SERVICE_CALLER` (`shared.ts`) lets that connection
   * through.
   */
  readonly service: string;
}

/**
 * What `permissionGuard` checks: one permission in one organization. Use it
 * alone only where the caller names the organization (an organization argument)
 * or the caller's access is settled before any record is loaded; after a lookup
 * by id, use `recordGuard`.
 */
export interface PermissionGuardOptions {
  readonly scope: BlockSqlScope;
  readonly tenant: string;
  readonly permission: string;
  /** The PL/pgSQL that runs when the caller lacks `permission`. */
  readonly refused: string;
  readonly service: string;
}

/** Runs `refused` unless the caller is the service caller or holds `permission`. */
export function permissionGuard(options: PermissionGuardOptions): string {
  return `if not (${options.service} or ${options.scope.can(options.tenant, options.permission)}) then
    ${options.refused}
  end if;`;
}

/** The guard of a function that takes a record's id; see `RecordGuardOptions`. */
export function recordGuard(options: RecordGuardOptions): string {
  const { scope, tenant, service } = options;

  const { read, write } = options;

  const hidden =
    typeof read === "string"
      ? permissionGuard({
          scope,
          tenant,
          service,
          permission: read,
          refused: options.missing,
        })
      : `if not (${service} or ${read.test(tenant)}) then
    ${options.missing}
  end if;`;

  if (write === undefined || write === read) {
    return hidden;
  }

  const refused = permissionGuard({
    scope,
    tenant,
    service,
    permission: write,
    refused: options.forbidden,
  });

  return `${hidden}\n  ${refused}`;
}

/**
 * A lookup of a record by id, the PL/pgSQL that runs when no row matched, and
 * the guard that follows, as one block: a function that loads a record can't
 * branch on `not found` without the guard that keeps another organization's
 * record from answering differently than a missing id. `lookup` is the whole
 * `select ... into ...;` statement, `missing` what the function runs for an id
 * that doesn't exist, and `guard` a `recordGuard` result or a block helper that
 * returns one. A lookup that needs no guard, such as a row the function just
 * wrote, keeps its own `if not found then`.
 */
export function loadRecord(
  lookup: string,
  missing: string,
  guard: string,
): string {
  return `${lookup}
  if not found then
    ${missing}
  end if;
  ${guard}`;
}
