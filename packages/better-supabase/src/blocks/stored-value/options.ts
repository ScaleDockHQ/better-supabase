import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks['stored-value'].options`. */
export type StoredValueSqlOptions = {
  /**
   * Days a gift card issued without an `expiresAt` stays valid. Default `0`:
   * such a card never expires. Some markets set a minimum validity for gift
   * cards, so check the local rule before choosing a shorter term.
   */
  readonly giftCardValidDays?: number;
  /**
   * Enables stored-value product definitions for automatic issuance on paid
   * lines (B18).
   */
  readonly products?: boolean;
};

export const storedValueSqlOptions: BlockOptionsSchema<StoredValueSqlOptions> =
  blockOptions<StoredValueSqlOptions>({
    giftCardValidDays: option.number({ default: 0 }),
    products: option.boolean({ default: false }),
  });
