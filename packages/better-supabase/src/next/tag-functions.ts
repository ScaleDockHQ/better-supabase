import { tagFor } from "../core/tags.ts";

/**
 * One tag entry per table: callable as `tags.customers("org-1")`
 * (`bsb:customers@org-1`), with typed `.list(tenant?)`, `.tenant(tenant)` and
 * `.record(id, tenant?)` formatters.
 */
export interface TableTagEntry {
  (tenant?: string): string;
  readonly list: (tenant?: string) => string;
  readonly tenant: (tenant: string) => string;
  readonly record: (id: string, tenant?: string) => string;
}

/**
 * One tag function per table: `tags.customers("org-1")` is
 * `bsb:customers@org-1`, `tags.customers.record("c-1")` is `bsb:customers:c-1`,
 * and `tags.customers.record("c-1", "org-1")` is `bsb:customers@org-1:c-1`.
 */
export type TableTagFunctions<T extends string> = {
  readonly [K in T]: TableTagEntry;
};

/**
 * A tag per table as a function of the tenant, declared once. A reader lists it
 * in `bsb.tenant(org, permission, { tags: [tags.customers(id)] })` and an
 * action in `tags: ({ tenant }) => [tags.customers(tenant)]`, so both sides
 * name the same entry. Without a tenant it is the table's own tag, which every
 * mutation expires (ADR 1256).
 *
 * ```ts
 * export const tags = defineTags(["customers", "invoices"]);
 * ```
 */
export function defineTags<const T extends readonly string[]>(
  tables: T,
): TableTagFunctions<T[number]> {
  // SAFETY: one callable entry per listed table, matching TableTagFunctions.
  return Object.fromEntries(
    tables.map((table) => {
      const list = (tenant?: string): string =>
        tagFor(table, undefined, tenant === undefined ? {} : { tenant });

      const entry = Object.assign(list, {
        list,
        tenant: (tenant: string): string =>
          tagFor(table, undefined, { tenant }),
        record: (id: string, tenant?: string): string =>
          tagFor(table, id, tenant === undefined ? {} : { tenant }),
      });

      return [table, entry];
    }),
  ) as TableTagFunctions<T[number]>;
}
