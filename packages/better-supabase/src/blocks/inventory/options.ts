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
   * Where reorder settings live. `location` (the default) keeps them on each
   * stock level. `variant` also keeps one setting per variant across all its
   * locations (`stock_reorder_settings`), set with a null location.
   */
  readonly reorder?: "location" | "variant";
  /**
   * `false` leaves out the purchase order functions (save, place, receive,
   * cancel, requisitions and drop ship into an order) for an app that writes
   * its own purchase orders. The mapped tables stay readable, so the invoices
   * block's three-way match and the purchase order document still work.
   * `"unchecked"` renders the save, place, receive, cancel and close functions
   * under `_unchecked` names instead, without a permission check and executable
   * by the service role only, for the app's own security definer functions that
   * checked the caller first. The requisitions and drop ships that write orders
   * for a user are left out, as with `false`. ADR 1411. Default `true`.
   */
  readonly purchaseOrderFunctions?: boolean | "unchecked";
  /**
   * The one record type every purchase order's supplier has, such as
   * `"company"`. Map `columns.purchaseOrders.supplierType` to null when your
   * table has no type column. Another `supplier_type` is refused with
   * `INVENTORY_SUPPLIER_INVALID`.
   */
  readonly purchaseSupplier?: string;
  /**
   * `true` lets a purchase order have no location. Its quantities then don't
   * count as incoming stock, and every received line names the location it went
   * to. Default `false`.
   */
  readonly optionalPurchaseLocation?: boolean;
  /**
   * `true` lets one purchase order carry a variant on several lines: the
   * block's own lines table drops its unique key on order and variant, and
   * saving an order accepts a repeated variant.
   */
  readonly repeatPurchaseVariants?: boolean;
  /**
   * The location an imported stock count without a location goes to when the
   * organization has no active location: `import_stock_count` creates it, or
   * reactivates the archived one with this code. Inventory's own locations
   * table only. Unset, such a count fails as before. `onUnknown: "default"`
   * also sends a count whose location (code or id) is not in the organization
   * there, and `onAmbiguous: "default"` a count without a location in an
   * organization with more than one active location. Both default to `"error"`,
   * which refuses such a count as before. Each count sent there by a flag
   * carries the item warning `IMPORT_COUNT_LOCATION_DEFAULTED` with the
   * location it named.
   */
  readonly defaultCountLocation?: {
    readonly code: string;
    readonly name: string;
    readonly onUnknown?: "error" | "default";
    readonly onAmbiguous?: "error" | "default";
  };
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
   * How a partial release (a non-null quantity below what is open) treats held
   * stock vs backorders: `"backorder-first"` (the default) reduces backorder
   * before held stock; `"held-only"` releases held stock only (newest-first on
   * `release_line_allocations`) while a full release (`quantity` null) still
   * closes backorders too.
   */
  readonly partialRelease?: "backorder-first" | "held-only";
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
  /**
   * `true` checks the shape of a reorder setting, on stock levels and on the
   * variant-wide settings: a reorder point needs a reorder quantity or a
   * maximum, and a maximum is at least the reorder point. The setters refuse a
   * call that breaks them with `INVENTORY_REORDER_INVALID`, so set the quantity
   * or maximum before the point. The table checks are added not valid and
   * validated once no row breaks them. Default `false`.
   */
  readonly reorderChecks?: boolean;
  /**
   * `true` adds the `closed` purchase order status and `close_purchase_order`:
   * a placed order the supplier will not complete is closed short, and what is
   * still on backorder stops counting as incoming and becomes the canceled
   * quantity of its line. It records `purchase_order.closed`. Over your own
   * table, map the label in `values.purchaseOrders.status` when the app stores
   * another value. Default `false`.
   */
  readonly closedStatus?: boolean;
  /**
   * Lets a purchase order line receive more than it still owes: `true` for any
   * amount, or a tolerance in percent of the line's open quantity, such as
   * `10`. The extra units go into stock but never lower incoming stock below
   * what the order still owes. `"confirm"` allows any amount on a received line
   * that says so with `allowOverReceipt`, and refuses the others. With any of
   * them a fully received order takes a later delivery too. Default `false`:
   * `INVENTORY_OVER_RECEIPT`.
   */
  readonly overReceipt?: boolean | number | "confirm";
  /**
   * `"percent"` when your own purchase order lines table keeps the tax rate as
   * a percentage, such as `vat_rate numeric(5, 2)`: the block writes the
   * `taxRateBps` of each line divided by 100. Default `"bps"`.
   */
  readonly lineRates?: "bps" | "percent";
  /** Stock count options (B8). */
  readonly counts?: unknown;
  /** Incoming derivation options (B7). */
  readonly incoming?: unknown;
  /** Enforces at most one open allocation per document line (B1). */
  readonly oneAllocationPerLine?: boolean;
  /**
   * Enables serial-backed asset unit lifecycle helpers (B2). `upsertAsset`
   * names an app function `(tenant, variant uuid, serial text, asset jsonb)`
   * returning jsonb with an `id`, which `receive_asset_unit` calls instead of
   * the assets block's `create_asset` or the `asset.id` it is given.
   */
  readonly serialAssets?: boolean | { readonly upsertAsset?: string };
  /** Time zone or function used for period checks on effective dates (B1). */
  readonly timeZone?: unknown;
};

export const inventorySqlOptions: BlockOptionsSchema<InventorySqlOptions> =
  blockOptions<InventorySqlOptions>({
    receiptInspection: option.string(),
    templates: option.boolean({ default: false }),
    reorder: option.string({ default: "location" }),
    purchaseOrderFunctions: option.unknown<boolean | "unchecked">(),
    purchaseSupplier: option.string(),
    optionalPurchaseLocation: option.boolean({ default: false }),
    repeatPurchaseVariants: option.boolean({ default: false }),
    defaultCountLocation: option.unknown<{
      readonly code: string;
      readonly name: string;
      readonly onUnknown?: "error" | "default";
      readonly onAmbiguous?: "error" | "default";
    }>(),
    uncheckedAllocations: option.boolean({ default: false }),
    releasedAllocations: option.string({ default: "keep" }),
    partialRelease: option.string<"backorder-first" | "held-only">({
      default: "backorder-first",
    }),
    transferBackorders: option.boolean({ default: true }),
    mergeTransfers: option.boolean({ default: false }),
    reorderChecks: option.boolean({ default: false }),
    closedStatus: option.boolean({ default: false }),
    overReceipt: option.unknown<boolean | number | "confirm">(),
    lineRates: option.string<"bps" | "percent">({ default: "bps" }),
    counts: option.unknown(),
    incoming: option.unknown(),
    oneAllocationPerLine: option.boolean({ default: false }),
    serialAssets: option.unknown<boolean | { readonly upsertAsset?: string }>(),
    timeZone: option.unknown(),
  });
