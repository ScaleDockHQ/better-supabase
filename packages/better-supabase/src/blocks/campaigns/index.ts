export {
  createCampaigns,
  type Campaign,
  type CampaignAudienceMember,
  type CampaignAudiencePreview,
  type CampaignChannel,
  type CampaignConversion,
  type CampaignDelivery,
  type CampaignDispatchReport,
  type CampaignFeedbackKind,
  type CampaignHeldBackReason,
  type CampaignInput,
  type CampaignLaunchApproval,
  type CampaignMessage,
  type CampaignRecipient,
  type CampaignRecipientStatus,
  type Campaigns,
  type CampaignSender,
  type CampaignsOptions,
  type CampaignStats,
  type CampaignStatus,
  type CampaignSuppression,
  type CampaignSuppressionReason,
  type CampaignTestReport,
  type CampaignUnsubscribeOptions,
} from "./campaigns.ts";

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

export { campaignsBlock } from "./manifest.ts";

export {
  campaignsSqlOptions,
  type CampaignAddressColumns,
  type CampaignsSqlOptions,
} from "./options.ts";

export { campaignInputSchema } from "./schemas.ts";

export { campaignsEvents } from "./events.ts";
