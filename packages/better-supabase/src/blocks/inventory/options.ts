import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.inventory.options`. */
export type InventorySqlOptions = {
  /**
   * An inspection kind of the inspections block (`blocks.inspections.options
   * .kinds`): each goods receipt opens an inspection of that kind.
   */
  readonly receiptInspection?: string;
  /** Purchase orders can be template rows. ADR 0244. */
  readonly templates?: boolean;
  /**
   * The location an imported stock count without a location goes to when the
   * organization has no active location: `import_stock_count` creates it, or
   * reactivates the archived one with this code. Inventory's own locations
   * table only. Unset, such a count fails as before.
   */
  readonly defaultCountLocation?: {
    readonly code: string;
    readonly name: string;
  };
};

export const inventorySqlOptions: BlockOptionsSchema<InventorySqlOptions> =
  blockOptions<InventorySqlOptions>({
    receiptInspection: option.string(),
    templates: option.boolean({ default: false }),
    defaultCountLocation: option.unknown<{
      readonly code: string;
      readonly name: string;
    }>(),
  });
