import type {
  CatalogForeignKey,
  CatalogIndex,
  CatalogTable,
} from "../introspect/types.ts";

/** `name` with regular expression characters escaped. */
const escape = (name: string): string =>
  name.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/**
 * Whether a partial index's predicate only skips rows where a key column is
 * null, like `(customer_id IS NOT NULL)`: those rows reference nothing, so the
 * index still serves the key. Any other predicate (`deleted_at IS NULL`) leaves
 * rows out that a delete on the referenced table has to find.
 */
const skipsNullKeys = (
  predicate: string | null | undefined,
  columns: readonly string[],
): boolean => {
  if (!predicate) {
    return false;
  }

  return predicate
    .split(/\s+AND\s+/i)
    .every((part) =>
      columns.some((column) =>
        new RegExp(
          `^\\(*\\s*"?${escape(column)}"?\\s+IS\\s+NOT\\s+NULL\\s*\\)*$`,
          "i",
        ).test(part.trim()),
      ),
    );
};

/**
 * Whether the first `columns.length` columns of an index are exactly `columns`,
 * in any order (a set, not a sequence), and it holds every row that references
 * something.
 */
export const coversKey = (
  index: CatalogIndex,
  columns: readonly string[],
): boolean =>
  (!index.partial || skipsNullKeys(index.predicate, columns)) &&
  index.columns.length >= columns.length &&
  index.columns
    .slice(0, columns.length)
    .every((column) => columns.includes(column));

/** Foreign keys of `table` that no index starts with. */
export const unindexedForeignKeys = (
  table: CatalogTable,
): CatalogForeignKey[] =>
  table.foreignKeys.filter(
    (key) => !table.indexes.some((index) => coversKey(index, key.columns)),
  );

/**
 * The foreign keys `index` is the only cover of: dropping it would leave each
 * of them without an index.
 */
export const soleCoverOf = (
  table: CatalogTable,
  index: string,
): CatalogForeignKey[] => {
  const own = table.indexes.find((entry) => entry.name === index);

  if (own === undefined) {
    return [];
  }

  return table.foreignKeys.filter(
    (key) =>
      coversKey(own, key.columns) &&
      !table.indexes.some(
        (other) => other.name !== index && coversKey(other, key.columns),
      ),
  );
};
