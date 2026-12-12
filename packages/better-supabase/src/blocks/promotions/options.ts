import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.promotions.options`. */
export type PromotionsSqlOptions = {
  /**
   * The line-items documents that take document discounts and promotion codes:
   * `quote` (the quotes block) and `invoice` (the invoices block). Each gets
   * percentage or fixed discounts on the whole document, by hand or from a
   * code, which its totals take off before tax. Unset, carts are the only place
   * a promotion applies.
   */
  readonly documents?: readonly string[];
};

export const promotionsSqlOptions: BlockOptionsSchema<PromotionsSqlOptions> =
  blockOptions<PromotionsSqlOptions>({ documents: option.strings() });
