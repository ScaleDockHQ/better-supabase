import { isRecord } from "./guards.ts";

const KIND = /^[a-z][a-z0-9_]{0,62}$/u;
const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/u;
const MAX_SCOPES = 20;

/** How a scope compares the row to the caller (ADR 1386). */
export const ROW_SCOPE_RELATIONS = ["link", "owner", "via"] as const;

export type RowScopeRelation = (typeof ROW_SCOPE_RELATIONS)[number];

/**
 * One scope of a record type. A `link` scope restricts a caller who has an
 * assignment of the kind to rows whose `column` holds one of the assigned
 * values. An `owner` scope restricts them to rows whose `column` is their own
 * user id. A `via` scope shows a row only when the record its `column` points
 * at is visible to the caller, so invoices follow their customers.
 */
export interface RowScope {
  readonly relation: RowScopeRelation;
  /** The column of the record type's table. */
  readonly column: string;
  /** Whether a row with no value in the column is visible. Default true. */
  readonly nullVisible: boolean;
  /** For `via`: the record type the column points at. */
  readonly via: string | undefined;
}

/** A scope and the kind (its key) that assignments name. */
export interface ResolvedRowScope extends RowScope {
  readonly kind: string;
}

/**
 * `blocks["row-scopes"].on.<type>` checked: `{ scopes: { <kind>: { column,
 * relation?, nullVisible?, via? } } }`. `relation` is `link` unless the entry
 * has `via` or says `owner`.
 */
export function resolveRowScopes(
  where: string,
  settings: unknown,
): readonly ResolvedRowScope[] {
  const scopes: unknown = isRecord(settings) ? settings["scopes"] : undefined;

  if (!isRecord(scopes) || Object.keys(scopes).length === 0) {
    throw new TypeError(
      `${where}.scopes must be an object keyed by scope kind with at least one scope`,
    );
  }

  const entries = Object.entries(scopes);

  if (entries.length > MAX_SCOPES) {
    throw new TypeError(
      `${where}.scopes holds at most ${String(MAX_SCOPES)} scopes per record type`,
    );
  }

  return entries.map(([kind, entry]) => {
    const at = `${where}.scopes.${kind}`;

    if (!KIND.test(kind)) {
      throw new TypeError(
        `${at}: "${kind}" is not a scope kind (lower snake, at most 63 characters)`,
      );
    }

    if (!isRecord(entry)) {
      throw new TypeError(`${at} must be { column, relation?, nullVisible? }`);
    }

    for (const name of Object.keys(entry)) {
      if (!["column", "relation", "nullVisible", "via"].includes(name)) {
        throw new TypeError(
          `${at}.${name} is not an option. Options: column, relation, nullVisible, via`,
        );
      }
    }

    const column: unknown = entry["column"];

    if (typeof column !== "string" || !COLUMN.test(column)) {
      throw new TypeError(`${at}.column must be a column name`);
    }

    const nullVisible: unknown = entry["nullVisible"];

    if (nullVisible !== undefined && typeof nullVisible !== "boolean") {
      throw new TypeError(`${at}.nullVisible must be true or false`);
    }

    const via: unknown = entry["via"];

    const relation: unknown =
      entry["relation"] ?? (via === undefined ? "link" : "via");

    if (
      typeof relation !== "string" ||
      !ROW_SCOPE_RELATIONS.some((name) => name === relation)
    ) {
      throw new TypeError(
        `${at}.relation must be one of ${ROW_SCOPE_RELATIONS.join(", ")}`,
      );
    }

    if (via !== undefined && relation !== "via") {
      throw new TypeError(`${at}.via needs the via relation`);
    }

    if (relation === "via" && (typeof via !== "string" || via === "")) {
      throw new TypeError(
        `${at}.via must name the record type the column points at`,
      );
    }

    return {
      kind,
      // SAFETY: relation was checked against ROW_SCOPE_RELATIONS above.
      relation: relation as RowScopeRelation,
      column,
      nullVisible: nullVisible !== false,
      via: typeof via === "string" ? via : undefined,
    };
  });
}
