export {
  CHAT_CATALOG_MISSING,
  type ChatAdapterCapabilities,
  type ChatCapabilitySupport,
  capabilitiesOf,
} from "./capabilities.ts";

export {
  channelAdapter,
  type ChannelAdapterOptions,
  type ChatLike,
  type InboxWebhookOptions,
  maintain,
  type MaintainOptions,
  type MaintainResult,
  webhook,
} from "./channels.ts";

export {
  type DrainResult,
  type ImportFilesOptions,
  type InboundHandler,
  inboundHandler,
  type InboundHandlerOptions,
  type MirrorThread,
} from "./inbound.ts";

export {
  deliver,
  type DeliverFile,
  type DeliverOptions,
  type InboxOutboundJob,
} from "./outbound.ts";

export {
  DELIVERY_PARSERS,
  type DeliveryParser,
  type DeliveryUpdate,
  messengerDeliveries,
  type ParsedDeliveries,
  twilioDeliveries,
  whatsappDeliveries,
} from "./delivery.ts";

export {
  chatErrorOf,
  conversationIdOf,
  decodeInboxThreadId,
  inboxThreadId,
} from "./inbox-adapter-helpers.ts";

export type {
  InboxActionEvent,
  InboxActor,
  InboxOutgoingFile,
  InboxReactionEvent,
} from "./inbox-adapter-parts.ts";

export type {
  InboxAdapter,
  InboxAdapterOptions,
  InboxBotJob,
  InboxThread,
} from "./inbox-adapter-types.ts";

export { inboxAdapter, inboxIdentityOf } from "./inbox-adapter.ts";

export {
  acquireThreadLease,
  type HeldThreadLease,
  type ThreadLease,
  ThreadLeaseBusyError,
  ThreadLeaseLostError,
  type ThreadLeaseOptions,
  type ThreadLeaseState,
  withThreadLease,
} from "./lease.ts";

export {
  INBOX_STOP_ACTION,
  type StopActionChat,
  stopOnAction,
  type StopOnActionOptions,
} from "./stop.ts";

export {
  approvalLink,
  approvalPrompt,
  type ApprovalPromptOptions,
  type BotJobEnqueueOptions,
  type BotJobs,
  botJobs,
  type BotJobsOptions,
  chatActionOf,
  type ChatActionDecision,
  type ChatActionRefusal,
  chatActions,
  type ChatActionsOptions,
  chatIdentityOf,
  type ChatIdentityOptions,
  type EnqueuedBotJob,
  resolveChatAuthor,
} from "./identity.ts";

export {
  chatHistory,
  chatHistoryContactKey,
  type ChatHistoryOptions,
  type ChatHistoryTarget,
  chatHistoryUserKey,
  eraseChatHistory,
} from "./history.ts";

export {
  type ChatInstallation,
  type ChatInstallations,
  type ChatInstallationsOptions,
  createChatInstallations,
  type InstallInput,
} from "./installations.ts";

export {
  type InteractiveParser,
  type ChatInteractiveAction,
  type ParsedInteractive,
  INTERACTIVE_PARSERS,
  whatsappInteractive,
  whatsappInteractiveOf,
} from "./interactive.ts";

export {
  type ChatWebhookPipeline,
  type ChatWebhookPipelineOptions,
  chatWebhookPipeline,
} from "./pipeline.ts";

export {
  ChatWindowClosedError,
  sendWithinWindowOrTemplate,
  type SendWithinWindowOptions,
  WHATSAPP_WINDOW_MS,
  whatsappReplyState,
  type WhatsappReplyState,
  type WhatsappTemplate,
  type WhatsappTemplateAdapter,
  whatsappWindowOpen,
  type WindowedThread,
} from "./whatsapp.ts";

export {
  chatEventOf,
  type ChatWebhookResult,
  type ChatInboundEvent,
  type ChatInboundStore,
  type ChatOutboundMessage,
  type ChatWebhookEvent,
  type ChatWebhookPayload,
  type ChatWebhookSink,
  inboxStore,
} from "./store.ts";

export {
  createSupabaseState,
  type SupabaseState,
  type SupabaseStateOptions,
} from "./state.ts";

export {
  type InboxTurnApprovals,
  InboxTurnApprovalsError,
  type InboxTurnMessage,
  inboxTurnStore,
  type InboxTurnStoreOptions,
} from "./turn-store.ts";

export {
  inboxTurnStop,
  type InboxTurnStopOptions,
  type InboxTurnStopResult,
  TURN_STOP_TTL_MS,
  type TurnStopRequest,
  type TurnStopResume,
  type TurnStopState,
} from "./turn-stop.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../core/block-transport.ts";

export type { BlockTransport } from "../core/block-transport.ts";
