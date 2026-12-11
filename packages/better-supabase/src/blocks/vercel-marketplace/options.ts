import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.vercel-marketplace.options`. */
export type VercelMarketplaceSqlOptions = {
  /**
   * The currency an invoice takes when the webhook names none: an ISO 4217 code
   * such as `USD`. The webhook handler reads it too, to turn the invoice total
   * into minor units.
   */
  readonly currency?: string;
};

export const vercelMarketplaceSqlOptions: BlockOptionsSchema<VercelMarketplaceSqlOptions> =
  blockOptions<VercelMarketplaceSqlOptions>({
    currency: option.string({ default: "USD", client: true }),
  });
