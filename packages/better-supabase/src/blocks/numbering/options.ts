import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** One numbered entity of `blocks.numbering.options.entities`. */
export type NumberSequenceEntityOptions = {
  readonly period:
    | "none"
    | "year"
    | "month"
    | "format"
    | { readonly fiscalYearStartMonth: number };
  readonly format: string;
  /**
   * A tenant's own format: `column` is `schema.table.column`, `key` holds the
   * tenant id (default `id`).
   */
  readonly formatFrom?: { readonly column: string; readonly key?: string };
  readonly periodFrom?: { readonly column: string; readonly key?: string };
  /**
   * `schema.table`. With only `column`, the table of the subject named like the
   * entity.
   */
  readonly table?: string;
  /** The number column. Defaults to `number` when `table` is set. */
  readonly column?: string;
  readonly sequenceColumn?: string;
  readonly tenantColumn?: string;
  readonly periodColumn?: string;
  readonly assignOn?: string;
  readonly permission?: string;
  /**
   * Numbers a document by the tenant's `number_rules` first (priority order,
   * filter and pattern), then by `format`. Needs `table` and `column`.
   */
  readonly rules?: boolean;
};

/** `blocks.numbering.options`. */
export type NumberingSqlOptions = {
  readonly entities?: Readonly<Record<string, NumberSequenceEntityOptions>>;
};

export const numberingSqlOptions: BlockOptionsSchema<NumberingSqlOptions> =
  blockOptions<NumberingSqlOptions>({
    entities:
      option.unknown<Readonly<Record<string, NumberSequenceEntityOptions>>>(),
  });
