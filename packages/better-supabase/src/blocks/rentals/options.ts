import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.rentals.options`. */
export type RentalsSqlOptions = {
  /**
   * Adds a gist exclusion constraint (ADR 0198) so an asset's reservations,
   * rentals on the road and blocks never overlap, turnover included. The
   * functions check it anyway; the constraint also guards direct writes. Needs
   * `btree_gist`, which the module creates. Default `false`.
   */
  readonly noOverlap?: boolean;
  /**
   * The IANA zone a rental's days, weeks, months and seasons are counted in, so
   * a day across a daylight saving change is still one day. Default `UTC`.
   */
  readonly timeZone?: string;
  /** Asset kind filter for rental units (R1). */
  readonly assetKind?: string;
  /** Enables due-event reminder runner (R8). */
  readonly dueEvents?: boolean;
  /** Pricing options (R2). */
  readonly pricing?: unknown;
};

export const rentalsSqlOptions: BlockOptionsSchema<RentalsSqlOptions> =
  blockOptions<RentalsSqlOptions>({
    noOverlap: option.boolean({ default: false }),
    timeZone: option.string({ default: "UTC" }),
    assetKind: option.string(),
    dueEvents: option.boolean({ default: false }),
    pricing: option.unknown(),
  });
