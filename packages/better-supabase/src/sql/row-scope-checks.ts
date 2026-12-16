import type { ResolvedRowScope } from "../core/row-scopes.ts";
import type { BlockSqlContext } from "./context.ts";
import type { RegisteredSubject } from "./subject-registry.ts";

import { isRecord } from "../core/guards.ts";
import { resolveRowScopes } from "../core/row-scopes.ts";
import { sqlIdent, sqlString } from "../core/template.ts";
import { registeredSubjects } from "./subject-registry.ts";

/** How a scope check names the row and what it may assume about the reader. */
export interface RowScopeCheckTarget {
  /** Qualifies a `row-scopes` function. */
  readonly fn: (name: string) => string;
  /** The alias or variable that holds the row, `undefined` inside a policy. */
  readonly row: string | undefined;
  /** The row of a `via` check. A policy names the table, which has no alias. */
  readonly outer: string;
  /**
   * What a linked record has to pass besides existing. A policy leaves it out,
   * because row level security already hides the linked record.
   */
  readonly linked?: (target: RegisteredSubject, alias: string) => string;
}

/**
 * The SQL that is true when the caller may see a row under one scope. A caller
 * without an assignment of the kind in the row's tenant sees every row.
 */
export function rowScopeCheck(
  subject: RegisteredSubject,
  scope: ResolvedRowScope,
  registry: readonly RegisteredSubject[],
  target: RowScopeCheckTarget,
): string {
  const prefix = target.row === undefined ? "" : `${target.row}.`;
  const column = `${prefix}${sqlIdent(scope.column)}`;
  const tenant = `${prefix}${subject.tenant ?? ""}`;
  const type = sqlString(subject.type);

  const restricted = (kind: string): string =>
    `${tenant} = any(array(select ${target.fn("row_scope_tenants")}(${kind}, ${type})))`;

  const empty = scope.nullVisible ? `${column} is null or ` : "";

  switch (scope.relation) {
    case "link": {
      return `(not (${restricted(sqlString(scope.kind))}) or ${empty}${column} = any(array(select ${target.fn("row_scope_values")}(${sqlString(scope.kind)}, ${type}))))`;
    }

    case "owner": {
      return `(not (${restricted(sqlString(scope.kind))}) or ${empty}${column} = (select auth.uid()))`;
    }

    case "via": {
      const other = registry.find((item) => item.type === scope.via);

      if (other === undefined) {
        throw new TypeError(
          `row-scopes: unknown record type ${scope.via ?? ""}`,
        );
      }

      const alias = target.row === undefined ? "v" : `${target.row}_v`;

      return `(not (${restricted("null::text")}) or ${empty}exists (select 1 from ${other.qualified} ${alias} where ${alias}.${other.id} = ${target.outer}.${sqlIdent(scope.column)}${target.linked?.(other, alias) ?? ""}))`;
    }

    default: {
      const never: never = scope.relation;

      throw new TypeError(`Unknown row scope relation "${String(never)}"`);
    }
  }
}

/** Row scope conditions of a table; each is empty without a scope on it. */
export interface RowScopeFilter {
  /** ` and …`, true for a row in the caller's scopes. */
  visible(row: string): string;
  /** ` or … is not true`, for the check that rejects a row already read. */
  hidden(row: string): string;
  /** `visible` for a row that points at this table through `id`. */
  visibleId(id: string): string;
  /** `hidden` for a row that points at this table through `id`. */
  hiddenId(id: string): string;
}

/**
 * The row scopes a security definer read of a block's table has to apply
 * itself, because row level security does not run inside it. Every condition is
 * empty when `row-scopes` is not installed or declares no scope on the table's
 * record type. The module lists `row-scopes` in `integrates`.
 *
 * A `via` scope checks that the linked record is in the same tenant and inside
 * its own row scopes; the linked table's other policies do not apply here.
 */
export function rowScopeFilter(
  ctx: BlockSqlContext,
  table: string,
): RowScopeFilter {
  const on: unknown = ctx.installed("row-scopes")
    ? ctx.modules["row-scopes"]?.on
    : undefined;

  if (!isRecord(on)) {
    return {
      visible: () => "",
      hidden: () => "",
      visibleId: () => "",
      hiddenId: () => "",
    };
  }

  const registry = registeredSubjects(ctx.subjects, ctx.naming);
  const scopes = ctx.of("row-scopes");

  const checks = (
    subject: RegisteredSubject,
    row: string,
    seen: readonly string[],
  ): string => {
    const settings = on[subject.type];

    if (settings === undefined || subject.tenant === undefined) {
      return "";
    }

    return resolveRowScopes(`blocks.row-scopes.on.${subject.type}`, settings)
      .map(
        (scope) =>
          ` and ${rowScopeCheck(subject, scope, registry, {
            fn: (name) => scopes.fn(name),
            row,
            outer: row,
            linked: (other, alias) =>
              `${other.tenant === undefined ? "" : ` and ${alias}.${other.tenant} = ${row}.${subject.tenant ?? ""}`}${seen.includes(other.type) ? "" : checks(other, alias, [...seen, other.type])}`,
          })}`,
      )
      .join("");
  };

  const subjects = registry.filter(
    (subject) => subject.qualified === table && on[subject.type] !== undefined,
  );

  const visible = (row: string): string =>
    subjects.map((subject) => checks(subject, row, [subject.type])).join("");

  const inScope = (id: string): string | undefined => {
    const [subject] = subjects;

    return subject === undefined || visible("scoped") === ""
      ? undefined
      : `exists (select 1 from ${table} scoped where scoped.${subject.id} = ${id}${visible("scoped")})`;
  };

  const conditional = (
    check: string | undefined,
    wrap: (check: string) => string,
  ): string => (check === undefined || check === "" ? "" : wrap(check));

  return {
    visible,
    // A null check hides the row, as it does in a policy.
    hidden: (row) =>
      conditional(visible(row), (check) => ` or (true${check}) is not true`),
    visibleId: (id) => conditional(inScope(id), (check) => ` and ${check}`),
    hiddenId: (id) => conditional(inScope(id), (check) => ` or not ${check}`),
  };
}
