import type { AuthorizationFieldView } from "../config/authorization.ts";

import { isRecord } from "./guards.ts";

/**
 * The column of a masked view that carries the caller's decisions for the row,
 * as `{ "<column>": { "read": boolean, "write": boolean } }` (`RowFields`).
 */
export const FIELD_ACCESS_COLUMN = "field_access";

/** The hint of the `42501` error a refused field write raises. */
export const FIELD_NOT_WRITABLE_HINT = "field-not-writable";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/u;
const KEY = /^[a-z][a-z0-9_:.-]{0,127}$/iu;
const MAX_FIELDS = 50;
const MAX_MASK = 200;

/**
 * One guarded column (ADR 1385): who reads it, who writes it and what a caller
 * who may not read it sees.
 */
export interface FieldAccessRule {
  /**
   * The permission key a caller needs in the row's tenant to read the column.
   * Without it every caller who reads the row reads the column.
   */
  readonly read?: string;
  /**
   * The permission key a caller needs to change the column. Defaults to `read`,
   * so a column a caller may not read is one they may not write either. Without
   * both keys the column is not guarded.
   */
  readonly write?: string;
  /**
   * What a caller who may not read the column gets instead of the value: `null`
   * (the default) or a text such as `xxxx`, for a `text` column.
   */
  readonly mask?: string | null;
}

/** `blocks["field-access"].on.<type>`: the guarded columns of one record type. */
export interface FieldAccessSettings {
  readonly fields: Readonly<Record<string, FieldAccessRule>>;
}

/** A guarded column with its defaults applied. */
export interface ResolvedFieldRule {
  readonly column: string;
  readonly read: string | undefined;
  readonly write: string | undefined;
  /** `undefined` masks with null. */
  readonly mask: string | undefined;
}

/** `<table>_masked`: the masked read view of a table, in the table's schema. */
export function maskedViewName(table: string): string {
  return `${table}_masked`;
}

function key(where: string, value: unknown): string | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (typeof value !== "string" || !KEY.test(value)) {
    throw new TypeError(`${where} must be a permission key`);
  }

  return value;
}

/**
 * `blocks["field-access"].on.<type>` checked: `{ fields: { <column>: { read?,
 * write?, mask? } } }` with at least one key per column, and a mask only on a
 * column whose read is guarded.
 */
export function resolveFieldRules(
  where: string,
  settings: unknown,
): readonly ResolvedFieldRule[] {
  const fields: unknown = isRecord(settings) ? settings["fields"] : undefined;

  if (!isRecord(fields) || Object.keys(fields).length === 0) {
    throw new TypeError(
      `${where}.fields must be an object keyed by column name with at least one column`,
    );
  }

  const entries = Object.entries(fields);

  if (entries.length > MAX_FIELDS) {
    throw new TypeError(
      `${where}.fields guards at most ${String(MAX_FIELDS)} columns of a record type`,
    );
  }

  return entries.map(([column, rule]) => {
    const at = `${where}.fields.${column}`;

    if (!COLUMN.test(column)) {
      throw new TypeError(`${at}: "${column}" is not a column name`);
    }

    if (!isRecord(rule)) {
      throw new TypeError(`${at} must be { read?, write?, mask? }`);
    }

    for (const name of Object.keys(rule)) {
      if (name !== "read" && name !== "write" && name !== "mask") {
        throw new TypeError(
          `${at}.${name} is not an option. Options: read, write, mask`,
        );
      }
    }

    const read = key(`${at}.read`, rule["read"]);
    const write = key(`${at}.write`, rule["write"]) ?? read;
    const mask: unknown = rule["mask"];

    if (read === undefined && write === undefined) {
      throw new TypeError(
        `${at} needs a read or a write permission key, or remove the column`,
      );
    }

    if (mask !== undefined && mask !== null) {
      if (typeof mask !== "string" || mask.length > MAX_MASK) {
        throw new TypeError(
          `${at}.mask must be null or a text of at most ${String(MAX_MASK)} characters`,
        );
      }

      if (read === undefined) {
        throw new TypeError(
          `${at}.mask needs a read key: a column everyone reads has nothing to mask`,
        );
      }
    }

    return {
      column,
      read,
      write,
      mask: typeof mask === "string" ? mask : undefined,
    };
  });
}

/** The record types a `blocks["field-access"].on` setting guards. */
export type FieldAccessOn = Readonly<Record<string, unknown>>;

/** What `fieldAccessViews` reads of `config.recordTypes`. */
export type FieldAccessRecordTypes = Readonly<
  Record<string, { readonly table: string }>
>;

/**
 * The masked views `blocks["field-access"]` renders, as the `fieldViews` entry
 * the `providerReads` plugin takes: pass it as `providerReads({ fieldViews:
 * fieldAccessViews({ recordTypes, on }) })` to read each guarded table through
 * its view, with the caller's per-field decisions on each row as `fields`. It
 * works without an authorization provider. A type the `on` setting leaves out
 * has no view.
 */
export function fieldAccessViews(input: {
  readonly recordTypes: FieldAccessRecordTypes;
  readonly on: FieldAccessOn | readonly string[];
}): Readonly<Record<string, AuthorizationFieldView>> {
  const types = Array.isArray(input.on)
    ? input.on.map(String)
    : Object.keys(input.on);

  return Object.fromEntries(
    types.flatMap((type) => {
      const table = input.recordTypes[type]?.table;

      if (table === undefined) {
        throw new TypeError(
          `blocks["field-access"].on.${type}: register "${type}" in config.recordTypes first`,
        );
      }

      const dot = table.indexOf(".");
      const schema = dot === -1 ? "public" : table.slice(0, dot);
      const name = dot === -1 ? table : table.slice(dot + 1);

      return [
        [
          table,
          {
            view: `${schema}.${maskedViewName(name)}`,
            fieldsColumn: FIELD_ACCESS_COLUMN,
          },
        ],
      ];
    }),
  );
}
