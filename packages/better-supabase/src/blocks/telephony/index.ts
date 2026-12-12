export {
  createTelephony,
  type Call,
  type CallDirection,
  type CallInput,
  type CallStatus,
  type DialedCall,
  type PhoneNumber,
  type PhoneNumberInput,
  type ProviderCall,
  type RecordingMode,
  type Telephony,
  type TelephonyOptions,
  type TelephonyProvider,
} from "./telephony.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
  type BlockHooks,
  type BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
  type BlockTransport,
  type RpcClient,
} from "../../core/block-transport.ts";

export { telephonyBlock } from "./manifest.ts";

export {
  telephonySqlOptions,
  type TelephonyPartyColumns,
  type TelephonySqlOptions,
} from "./options.ts";

export { callInputSchema, phoneNumberInputSchema } from "./schemas.ts";

export { telephonyEvents } from "./events.ts";
