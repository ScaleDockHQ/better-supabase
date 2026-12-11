import type { Subject } from "../subjects.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";
import { quotedTable } from "../shared.ts";

/** How a match key is normalized before two records are compared. */
export type MatchKind = "email" | "phone" | "identifier" | "text" | "name";

/**
 * Every match kind, with the SQL that normalizes a column and its shortest
 * value.
 */
export const MATCH_KINDS: Readonly<
  Record<
    MatchKind,
    { readonly expr: (column: string) => string; readonly minimum: number }
  >
> = {
  // Case and surrounding spaces do not matter.
  email: { expr: (c) => `lower(btrim(${c}::text))`, minimum: 3 },
  // Digits only, the last nine of them: +31 6 1234 5678 equals 06-12345678.
  phone: {
    expr: (c) => `right(regexp_replace(${c}::text, '[^0-9]', '', 'g'), 9)`,
    minimum: 6,
  },
  // A VAT or chamber of commerce number: letters and digits, upper case.
  identifier: {
    expr: (c) => `upper(regexp_replace(${c}::text, '[^A-Za-z0-9]', '', 'g'))`,
    minimum: 4,
  },
  // Lower case with the spaces collapsed.
  text: {
    expr: (c) => `lower(btrim(regexp_replace(${c}::text, '\\s+', ' ', 'g')))`,
    minimum: 2,
  },
  // Words in any order, punctuation and case ignored: "Jansen, Piet" equals "piet jansen".
  name: {
    expr: (c) =>
      `(select string_agg(w, ' ' order by w) from regexp_split_to_table(lower(regexp_replace(${c}::text, '[^[:alnum:]]+', ' ', 'g')), ' ') w where w <> '')`,
    minimum: 2,
  },
};

/** One column a record type is compared on. */
export interface MatchKey {
  readonly column: string;
  readonly kind: MatchKind;
}

/** A column of another table that points at a record. */
export interface ReferenceColumn {
  /** `schema.table`, quoted. */
  readonly table: string;
  readonly column: string;
}

/** What `blocks.duplicates.on.<type>` configures. */
export interface DuplicateRule {
  readonly type: string;
  readonly subject: Subject;
  readonly match: readonly MatchKey[];
  readonly references: readonly ReferenceColumn[];
  readonly fill: readonly string[];
  /** `delete` removes the dropped record after its references moved. */
  readonly drop: "delete" | "keep";
}

/** The `on.<type>` keys this module reads next to the base ones. */
export const RULE_KEYS: readonly string[] = [
  "match",
  "references",
  "fill",
  "drop",
];

const COLUMN = /^[a-z_][a-z0-9_]*$/;

const REFERENCE =
  /^(?:([a-z_][a-z0-9_]*)\.)?([a-z_][a-z0-9_]*)\.([a-z_][a-z0-9_]*)$/;

function columnOf(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
}

function matchOf(where: string, raw: unknown): readonly MatchKey[] {
  if (raw === undefined) {
    return [];
  }

  if (!isRecord(raw)) {
    throw new TypeError(
      `${where}.match must map a column to one of ${Object.keys(MATCH_KINDS).join(", ")}`,
    );
  }

  return Object.entries(raw).map(([column, kind]) => {
    if (typeof kind !== "string" || !Object.hasOwn(MATCH_KINDS, kind)) {
      throw new TypeError(
        `${where}.match.${column} must be one of ${Object.keys(MATCH_KINDS).join(", ")}`,
      );
    }

    return {
      column: columnOf(`${where}.match key "${column}"`, column),
      // SAFETY: checked against MATCH_KINDS above.
      kind: kind as MatchKind,
    };
  });
}

function referencesOf(where: string, raw: unknown): readonly ReferenceColumn[] {
  if (raw === undefined) {
    return [];
  }

  if (!Array.isArray(raw)) {
    throw new TypeError(
      `${where}.references must list "schema.table.column" strings`,
    );
  }

  return raw.map((entry: unknown) => {
    const parts = typeof entry === "string" ? REFERENCE.exec(entry) : null;

    if (parts === null) {
      throw new TypeError(
        `${where}.references entries must look like "schema.table.column" or "table.column"`,
      );
    }

    return {
      table: quotedTable(`${parts[1] ?? "public"}.${parts[2] ?? ""}`),
      column: parts[3] ?? "",
    };
  });
}

/**
 * The duplicate rules of a subject: the columns it is matched on (`match`,
 * column to kind), the columns of other tables that point at it (`references`),
 * the columns the survivor takes from the dropped record when its own are null
 * (`fill`), and whether the dropped record is deleted (`drop`, default
 * `delete`).
 */
export function duplicateRule(
  instance: string,
  type: string,
  subject: Subject,
): DuplicateRule {
  const where = `blocks.${instance}.on.${type}`;
  const { extra } = subject;
  const fill = extra["fill"];
  const drop = extra["drop"];

  if (fill !== undefined && !Array.isArray(fill)) {
    throw new TypeError(`${where}.fill must list column names`);
  }

  if (drop !== undefined && drop !== "delete" && drop !== "keep") {
    throw new TypeError(`${where}.drop must be "delete" or "keep"`);
  }

  return {
    type,
    subject,
    match: matchOf(where, extra["match"]),
    references: referencesOf(where, extra["references"]),
    fill: (fill ?? []).map((column: unknown) =>
      columnOf(`${where}.fill entry`, column),
    ),
    drop: drop ?? "delete",
  };
}

/** `s."column"`, for the subject alias the id helpers use. */
export const subjectColumn = (column: string): string =>
  `s.${sqlIdent(column)}`;
