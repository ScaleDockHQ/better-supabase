import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A wallet as its events carry it. */
export interface ValueWalletEventData {
  readonly organizationId: string;
  readonly id: string;
  /** Null on a gift card that has no owner. */
  readonly partyType: string | null;
  readonly partyId: string | null;
  readonly kind: "credit" | "pack" | "gift_card";
  /** A currency such as `EUR`, or a unit key such as `lesson`. */
  readonly unit: string;
  readonly status: "active" | "closed";
}

/** A movement of stored value as its events carry it. */
export interface ValueMovementEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly walletId: string;
  readonly lotId: string | null;
  readonly kind: "issue" | "consume" | "expire" | "refund" | "restore";
  /** Minor units for money, whole units otherwise, as text. */
  readonly quantity: string;
  readonly unit: string;
  /** The wallet's spendable balance after the movement, as text. */
  readonly balance: string;
  /** The paid share that went to revenue, as text; negative on a restore. */
  readonly revenueAmount: string;
  /** The paid share that went back to the customer, as text. */
  readonly refundAmount: string;
  readonly currency: string | null;
  readonly referenceType: string | null;
  readonly referenceId: string | null;
}

/** The events of the `stored-value` block: type to data. */
export type StoredValueEvents = {
  readonly "value_wallet.opened": ValueWalletEventData;
  readonly "value_wallet.closed": ValueWalletEventData;
  readonly "value_movement.issued": ValueMovementEventData;
  readonly "value_movement.consumed": ValueMovementEventData;
  readonly "value_movement.expired": ValueMovementEventData;
  readonly "value_movement.refunded": ValueMovementEventData;
  readonly "value_movement.restored": ValueMovementEventData;
};

/** The `stored-value` block's event types, for its manifest and `onBlockEvent`. */
export const storedValueEvents: Events<StoredValueEvents> = defineEvents({
  "value_wallet.opened": event<ValueWalletEventData>(),
  "value_wallet.closed": event<ValueWalletEventData>(),
  "value_movement.issued": event<ValueMovementEventData>(),
  "value_movement.consumed": event<ValueMovementEventData>(),
  "value_movement.expired": event<ValueMovementEventData>(),
  "value_movement.refunded": event<ValueMovementEventData>(),
  "value_movement.restored": event<ValueMovementEventData>(),
});
