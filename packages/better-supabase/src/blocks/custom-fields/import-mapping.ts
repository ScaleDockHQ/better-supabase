import type { ImportItem } from "../imports/define-import.ts";

/** How `fieldValueItems` reads a table of rows, such as a parsed CSV. */
export interface FieldValueMapping {
  /** The import entity the rows' records were imported as, such as `deal`. */
  readonly entity: string;
  /** The column that holds each record's key in the import source. */
  readonly keyColumn: string;
  /** The key namespace the records were imported under; default none. */
  readonly scope?: string;
  /** Column name to the key of the custom field that takes its cells. */
  readonly columns: Readonly<Record<string, string>>;
}

/**
 * The `field_value` import items for a table of rows (ADR 1326): each mapped
 * column becomes one item per row, keyed `<record key>/<field key>`, that sets
 * the field on the record `entity`/`keyColumn` names in the import record map.
 * Import the records first (or in an earlier wave), then upsert these items as
 * entity `field_value`. An empty cell, and a row without a record key, makes no
 * item. The database checks each value against the field's type and scope.
 */
export function fieldValueItems(
  rows: readonly Readonly<
    Record<string, string | number | boolean | null | undefined>
  >[],
  mapping: FieldValueMapping,
): ImportItem[] {
  const items: ImportItem[] = [];

  for (const row of rows) {
    const record = row[mapping.keyColumn];

    if (record === undefined || record === null || String(record) === "") {
      continue;
    }

    for (const [column, field] of Object.entries(mapping.columns)) {
      const cell = row[column];

      if (cell === undefined || cell === null || cell === "") {
        continue;
      }

      items.push({
        key: `${String(record)}/${field}`,
        ...(mapping.scope === undefined ? {} : { scope: mapping.scope }),
        data: {
          field,
          value: cell,
          subject: { entity: mapping.entity, key: String(record) },
        },
      });
    }
  }

  return items;
}
