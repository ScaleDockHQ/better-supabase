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

const pad = (width: number): string => " ".repeat(width);

/**
 * The reasons a lookup keeps no guard of its own. Each names what already
 * settled the caller's access, so a reader can check the claim against the
 * function around it.
 *
 * - `organization argument`: the lookup filters on the organization the caller
 *   named, and the function checked the caller's access to it first.
 * - `own row`: the lookup is of a row of the calling user.
 * - `parent record`: the lookup is keyed by a record the function loaded and
 *   guarded earlier.
 * - `row being written`: a trigger looks up a row related to the row it
 *   validates, which the write's own policy already covered.
 * - `public by design`: the function reads published content for any caller.
 * - `guard before lookup`: the function checked the caller before it looked
 *   anything up.
 * - `read test in lookup`: the lookup's own `where` clause holds the caller's
 *   read test.
 * - `shared reference data`: the table holds rows no organization owns.
 * - `guard in function`: the function checks the caller in other statements,
 *   after a second lookup or a helper that the guard slot of `loadRecord` can't
 *   hold, or before the lookup.
 * - `row security`: the function is `security invoker`, so the caller's own
 *   row-level security decides what the lookup finds.
 * - `internal function`: a trigger or helper that no API role can call.
 * - `service caller`: only the service caller reaches the function.
 * - `claimed or matched by secret`: the row is found by a secret or a lease the
 *   caller holds, not by an id.
 */
export type UnguardedBecause =
  | "organization argument"
  | "own row"
  | "row security"
  | "guard in function"
  | "guard before lookup"
  | "read test in lookup"
  | "shared reference data"
  | "parent record"
  | "row being written"
  | "public by design"
  | "internal function"
  | "service caller"
  | "claimed or matched by secret";

function notFoundBranch(
  statement: string,
  missing: string,
  indent: number,
): string {
  return `${statement}
${pad(indent)}if not found then
${pad(indent + 2)}${missing}
${pad(indent)}end if;`;
}

/**
 * A lookup of a record by id, the PL/pgSQL that runs when no row matched, and
 * the guard that follows, as one block: a function that loads a record can't
 * branch on `not found` without the guard that keeps another organization's
 * record from answering differently than a missing id. `lookup` is the whole
 * `select ... into ...;` statement, `missing` what the function runs for an id
 * that doesn't exist, and `guard` a `recordGuard` result or a block helper that
 * returns one. `indent` is the column of the statement, 2 inside a function
 * body. A lookup that needs no guard by design uses `loadRecordUnguarded`, and
 * a check after a write uses `requireTouched`, `whenUntouched`, `whenAbsent`,
 * `requireRow` or `branchOnFound`. No emitter writes `if not found then`
 * itself, and `tests/sql/record-leaks.test.ts` fails on one that does.
 */
export function loadRecord(
  lookup: string,
  missing: string,
  guard: string,
  indent = 2,
): string {
  return `${notFoundBranch(lookup, missing, indent)}
${pad(indent)}${guard}`;
}

/**
 * A lookup that has no guard by design. `because` says why none is needed (see
 * `UnguardedBecause`), so a lookup of a record by id can't pass for one of
 * these: that one goes through `loadRecord`. The reason renders nothing, so the
 * argument is named with an underscore.
 */
export function loadRecordUnguarded(
  lookup: string,
  missing: string,
  _because: UnguardedBecause,
  indent = 2,
): string {
  return notFoundBranch(lookup, missing, indent);
}

/**
 * A write (an `update`, `delete`, `insert ... on conflict do nothing` or
 * `perform`) that must have touched a row, and the PL/pgSQL that runs when it
 * touched none: the row isn't there, or isn't in the state the write's `where`
 * clause requires.
 */
export function requireTouched(
  write: string,
  missing: string,
  indent = 2,
): string {
  return notFoundBranch(write, missing, indent);
}

/**
 * A write that falls back to `otherwise` when it touched no row: the
 * update-then-insert upsert, or an update that retries as an insert.
 */
export function whenUntouched(
  write: string,
  otherwise: string,
  indent = 2,
): string {
  return notFoundBranch(write, otherwise, indent);
}

/**
 * A lookup whose answer may be nothing: `otherwise` creates the record, or
 * takes the other path, when no row matched. A lookup that must find a row uses
 * `loadRecord`, `loadRecordUnguarded` or `requireRow`.
 */
export function whenAbsent(
  lookup: string,
  otherwise: string,
  indent = 2,
): string {
  return notFoundBranch(lookup, otherwise, indent);
}

/**
 * A `perform` that locks or probes a row the function needs, and the PL/pgSQL
 * that runs when there is none. It loads nothing, so no guard follows.
 */
export function requireRow(probe: string, missing: string, indent = 2): string {
  return notFoundBranch(probe, missing, indent);
}

/**
 * A statement followed by a `found` branch that has more than one arm:
 * `missing` runs when no row matched, and `otherwise` is the rest of the block,
 * the `else` or `elsif` arms and the closing `end if;`, written as it renders.
 * Use it only where neither `loadRecord`, `requireTouched` nor `whenAbsent`
 * fits, because the arms are the caller's own text.
 */
export function branchOnFound(
  statement: string,
  missing: string,
  otherwise: string,
  indent = 2,
): string {
  return `${statement}
${pad(indent)}if not found then
${pad(indent + 2)}${missing}
${otherwise}`;
}
