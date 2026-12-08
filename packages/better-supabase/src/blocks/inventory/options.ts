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
   * Also render `release_allocation_unchecked` and
   * `transfer_allocation_unchecked`: the same logic without the reserve
   * permission check, executable by the service role only, for the app's own
   * security definer functions that checked the caller first. ADR 1322.
   */
  readonly uncheckedAllocations?: boolean;
  /**
   * What a release does with an allocation it closes and that delivered
   * nothing: `keep` (the default) keeps the row with status `released`,
   * `delete` deletes it. A partly fulfilled allocation is kept as `fulfilled`
   * either way.
   */
  readonly releasedAllocations?: "keep" | "delete";
  /**
   * `false` makes `transfer_allocation` move held stock only: the backorder
   * stays with the old document, and an allocation that holds nothing fails
   * with `INVENTORY_QUANTITY_INVALID`. Default `true`.
   */
  readonly transferBackorders?: boolean;
  /**
   * `true` makes `transfer_allocation` add to the open allocation of the same
   * variant and location on the target line, when there is one, instead of
   * creating a second allocation. Default `false`.
   */
  readonly mergeTransfers?: boolean;
};

export const inventorySqlOptions: BlockOptionsSchema<InventorySqlOptions> =
  blockOptions<InventorySqlOptions>({
    receiptInspection: option.string(),
    templates: option.boolean({ default: false }),
    uncheckedAllocations: option.boolean({ default: false }),
    releasedAllocations: option.string({ default: "keep" }),
    transferBackorders: option.boolean({ default: true }),
    mergeTransfers: option.boolean({ default: false }),
  });
