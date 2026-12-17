export {
  createRentals,
  type AvailableRentalAsset,
  type Rental,
  type RentalBill,
  type RentalBillingInterval,
  type RentalBillingRun,
  type RentalBilledPeriod,
  type RentalHandover,
  type RentalInput,
  type RentalKind,
  type RentalLine,
  type RentalLineInput,
  type RentalLineKind,
  type RentalListOptions,
  type RentalPayment,
  type RentalPaymentInput,
  type RentalPeriod,
  type RentalQuote,
  type RentalRate,
  type RentalRateInput,
  type RentalReturn,
  type Rentals,
  type RentalsOptions,
  type RentalStatus,
  type RentalUnit,
} from "./rentals.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
} from "../../core/block-hooks.ts";

export type {
  BlockHooks,
  BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport, RpcClient } from "../../core/block-transport.ts";

export { rentalsBlock } from "./manifest.ts";

export { rentalsBinding } from "./record-binding.ts";

export { rentalInputSchema, rentalRateInputSchema } from "./schemas.ts";

export { rentalsEvents } from "./events.ts";

export type {
  RentalEventData,
  RentalInvoicedEventData,
  RentalLineAddedEventData,
  RentalPaidEventData,
  RentalRateEventData,
  RentalsEvents,
} from "./events.ts";
