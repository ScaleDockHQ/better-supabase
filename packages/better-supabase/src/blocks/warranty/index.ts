export {
  createWarranty,
  type Warranty,
  type WarrantyClaim,
  type WarrantyClaimCredit,
  type WarrantyClaimFeedback,
  type WarrantyClaimInput,
  type WarrantyClaimLine,
  type WarrantyClaimLineInput,
  type WarrantyClaimListOptions,
  type WarrantyOptions,
} from "./warranty.ts";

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

export { warrantyBlock } from "./manifest.ts";

export { warrantyEvents } from "./events.ts";

export type {
  WarrantyClaimCreditedEventData,
  WarrantyClaimFeedbackEventData,
  WarrantyClaimDecidedEventData,
  WarrantyClaimEventData,
  WarrantyClaimReceivedEventData,
  WarrantyEvents,
} from "./events.ts";

export {
  WARRANTY_FEEDBACK_STATUSES,
  type WarrantyFeedbackStatus,
} from "../../sql/modules/warranty-values.ts";

export type {
  WarrantyDecision,
  WarrantyLineKind,
  WarrantyStatus,
} from "../../sql/modules/warranty-values.ts";
