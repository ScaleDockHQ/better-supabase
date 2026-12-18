import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/**
 * `asset_location.created`, `asset_location.updated` and
 * `asset_location.archived`.
 */
export interface AssetLocationEventData {
  readonly organizationId: string;
  /** The location. */
  readonly id: string;
  /** `site`, `building`, `unit`, or the app's own kind. */
  readonly kind: string;
  readonly name: string;
  readonly parentId: string | null;
}

/** `asset.created`, `asset.updated`, `asset.assigned` and `asset.released`. */
export interface AssetEventData {
  readonly organizationId: string;
  /** The asset. */
  readonly id: string;
  /** Empty when the assets table has no kind column. */
  readonly kind: string | null;
  readonly name: string;
  /** `active`, `maintenance`, `retired` or a status of `options.statuses`. */
  readonly status: string;
  readonly locationId: string | null;
  /** `member` or a record type such as `party`, while assigned. */
  readonly assigneeType: string | null;
  readonly assigneeId: string | null;
}

/** `asset.transferred`: an asset moved to a new owner or into stock. */
export interface AssetTransferredEventData extends AssetEventData {
  /** `customer`, `stock`, `trade_in`, `loan` or `rental`. */
  readonly ownership: string;
  readonly previousOwnership: string | null;
  /** When the new owner took over, ISO 8601. */
  readonly effectiveAt: string;
}

/** `asset.acknowledged`: the holder confirmed they received the asset. */
export interface AssetAcknowledgedEventData extends AssetEventData {
  readonly assignmentId: string;
  /** ISO 8601. */
  readonly acknowledgedAt: string;
}

/** `asset.merged`: a duplicate asset was folded into this one. */
export interface AssetMergedEventData extends AssetEventData {
  readonly droppedId: string;
  readonly droppedName: string;
  /** Rows moved per `table.column`. */
  readonly moved: Readonly<Record<string, number>>;
}

/** `asset.depreciated`: one month of an asset's depreciation was booked. */
export interface AssetDepreciatedEventData {
  readonly organizationId: string;
  /** The depreciation row. */
  readonly id: string;
  readonly assetId: string;
  /** The first day of the month, `YYYY-MM-DD`. */
  readonly periodStart: string;
  /** Minor units, as text. */
  readonly amount: string;
  readonly currency: string;
  /** The accounting entry, when accounting books it. */
  readonly entryId: string | null;
}

/** `asset.disposed`: an asset was taken off the books. */
export interface AssetDisposedEventData {
  readonly organizationId: string;
  /** The asset. */
  readonly id: string;
  /** `YYYY-MM-DD`. */
  readonly disposedOn: string;
  /** The proceeds in minor units, as text. */
  readonly amount: string;
  readonly currency: string | null;
  /** The accounting entry, when accounting books it. */
  readonly entryId: string | null;
}

export interface AssetCustodyChangedEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly custodyId: string;
  readonly holderType: string;
  readonly holderId: string;
  readonly kind: string;
  readonly startedAt: string;
}

export interface AssetHoldEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly holdId: string;
  readonly kind: string;
  readonly sourceType: string;
  readonly sourceId: string;
}

/** The events of the `assets` block: type to data. */
export type AssetsEvents = {
  readonly "asset_location.created": AssetLocationEventData;
  readonly "asset_location.updated": AssetLocationEventData;
  readonly "asset_location.archived": AssetLocationEventData;
  readonly "asset_location.restored": AssetLocationEventData;
  readonly "asset.created": AssetEventData;
  readonly "asset.updated": AssetEventData;
  readonly "asset.assigned": AssetEventData;
  readonly "asset.released": AssetEventData;
  readonly "asset.acknowledged": AssetAcknowledgedEventData;
  readonly "asset.transferred": AssetTransferredEventData;
  readonly "asset.merged": AssetMergedEventData;
  readonly "asset.depreciated": AssetDepreciatedEventData;
  readonly "asset.disposed": AssetDisposedEventData;
  readonly "asset.custody_changed": AssetCustodyChangedEventData;
  readonly "asset.hold_placed": AssetHoldEventData;
  readonly "asset.hold_started": AssetHoldEventData;
  readonly "asset.hold_ended": AssetHoldEventData;
  readonly "asset.hold_expired": AssetHoldEventData;
  readonly "asset.hold_released": AssetHoldEventData;
};

/** The `assets` block's event types, for its manifest and `onBlockEvent`. */
export const assetsEvents: Events<AssetsEvents> = defineEvents({
  "asset_location.created": event<AssetLocationEventData>(),
  "asset_location.updated": event<AssetLocationEventData>(),
  "asset_location.archived": event<AssetLocationEventData>(),
  "asset_location.restored": event<AssetLocationEventData>(),
  "asset.created": event<AssetEventData>(),
  "asset.updated": event<AssetEventData>(),
  "asset.assigned": event<AssetEventData>(),
  "asset.released": event<AssetEventData>(),
  "asset.acknowledged": event<AssetAcknowledgedEventData>(),
  "asset.transferred": event<AssetTransferredEventData>(),
  "asset.merged": event<AssetMergedEventData>(),
  "asset.depreciated": event<AssetDepreciatedEventData>(),
  "asset.disposed": event<AssetDisposedEventData>(),
  "asset.custody_changed": event<AssetCustodyChangedEventData>(),
  "asset.hold_placed": event<AssetHoldEventData>(),
  "asset.hold_started": event<AssetHoldEventData>(),
  "asset.hold_ended": event<AssetHoldEventData>(),
  "asset.hold_expired": event<AssetHoldEventData>(),
  "asset.hold_released": event<AssetHoldEventData>(),
});
