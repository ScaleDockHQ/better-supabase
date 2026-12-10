import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A rental or a block as its events carry it. */
export interface RentalEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly assetId: string;
  readonly kind: "rental" | "block";
  /** Null on a block. */
  readonly partyType: string | null;
  readonly partyId: string | null;
  readonly status:
    | "quote"
    | "reserved"
    | "checked_out"
    | "returned"
    | "closed"
    | "cancelled";
  /** An ISO timestamp. */
  readonly startsAt: string;
  readonly endsAt: string;
  /** Null on a block. */
  readonly currency: string | null;
}

/** `rental.line_added`: a charge added to a rental. */
export interface RentalLineAddedEventData {
  readonly organizationId: string;
  /** The rental. */
  readonly id: string;
  readonly rentalId: string;
  readonly lineId: string;
  readonly kind: string;
  /** Minor units, as text. */
  readonly amount: string;
  readonly currency: string;
}

/** `rental.paid`: a payment posted on the ledger. */
export interface RentalPaidEventData {
  readonly organizationId: string;
  /** The rental. */
  readonly id: string;
  readonly transactionId: string;
  readonly amount: string;
  readonly currency: string;
}

/** A rental rate as its events carry it. */
export interface RentalRateEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly assetId: string | null;
  readonly assetKind: string | null;
  readonly unit: "hour" | "day" | "night" | "week" | "month";
  /** Minor units per unit, as text. */
  readonly price: string;
  readonly currency: string;
  readonly active: boolean;
}

/** The events of the `rentals` block: type to data. */
export type RentalsEvents = {
  readonly "rental.created": RentalEventData;
  readonly "rental.confirmed": RentalEventData;
  readonly "rental.extended": RentalEventData;
  readonly "rental.checked_out": RentalEventData;
  readonly "rental.returned": RentalEventData;
  readonly "rental.closed": RentalEventData;
  readonly "rental.cancelled": RentalEventData;
  readonly "rental.line_added": RentalLineAddedEventData;
  readonly "rental.paid": RentalPaidEventData;
  readonly "rental_rate.created": RentalRateEventData;
  readonly "rental_rate.updated": RentalRateEventData;
};

/** The `rentals` block's event types, for its manifest and `onBlockEvent`. */
export const rentalsEvents: Events<RentalsEvents> = defineEvents({
  "rental.created": event<RentalEventData>(),
  "rental.confirmed": event<RentalEventData>(),
  "rental.extended": event<RentalEventData>(),
  "rental.checked_out": event<RentalEventData>(),
  "rental.returned": event<RentalEventData>(),
  "rental.closed": event<RentalEventData>(),
  "rental.cancelled": event<RentalEventData>(),
  "rental.line_added": event<RentalLineAddedEventData>(),
  "rental.paid": event<RentalPaidEventData>(),
  "rental_rate.created": event<RentalRateEventData>(),
  "rental_rate.updated": event<RentalRateEventData>(),
});
