import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** Where a campaign goes out. */
export type CampaignChannel = "email" | "sms" | "whatsapp";

export type CampaignStatus =
  | "draft"
  | "scheduled"
  | "sending"
  | "sent"
  | "cancelled";

/** A campaign as its events carry it. */
export interface CampaignEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly key: string;
  readonly name: string;
  readonly channel: CampaignChannel;
  readonly status: CampaignStatus;
  readonly segmentId: string | null;
  readonly subjectType: string | null;
}

/** A test send: the campaign and how many addresses it went to. */
export interface CampaignTestSentEventData extends CampaignEventData {
  readonly addressCount: number;
}

/** A recipient of a campaign as its events carry it. */
export interface CampaignRecipientEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly campaignId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  readonly channel: CampaignChannel;
  /** Why a recipient was skipped; `null` on the other events. */
  readonly reason: string | null;
}

/** A suppression as its events carry it. The address is left out. */
export interface CampaignSuppressionEventData {
  readonly organizationId: string;
  readonly id: string;
  /** `*` for every channel. */
  readonly channel: string;
  readonly reason: "unsubscribed" | "bounce" | "complaint" | "manual";
  readonly source: string | null;
}

/** A conversion attributed to a campaign. */
export interface CampaignConversionEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly campaignId: string;
  readonly recipientId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  /** In minor units; `null` without a value. */
  readonly value: number | null;
  readonly currency: string | null;
}

/** The events of the `campaigns` block: type to data. */
export type CampaignsEvents = {
  readonly "campaign.created": CampaignEventData;
  readonly "campaign.updated": CampaignEventData;
  readonly "campaign.launched": CampaignEventData;
  readonly "campaign.sent": CampaignEventData;
  readonly "campaign.cancelled": CampaignEventData;
  readonly "campaign.test_sent": CampaignTestSentEventData;
  readonly "campaign_recipient.skipped": CampaignRecipientEventData;
  readonly "campaign_recipient.bounced": CampaignRecipientEventData;
  readonly "campaign_recipient.complained": CampaignRecipientEventData;
  readonly "campaign_recipient.unsubscribed": CampaignRecipientEventData;
  readonly "campaign_suppression.created": CampaignSuppressionEventData;
  readonly "campaign_suppression.deleted": CampaignSuppressionEventData;
  readonly "campaign_conversion.recorded": CampaignConversionEventData;
};

/** The `campaigns` block's event types, for its manifest and `onBlockEvent`. */
export const campaignsEvents: Events<CampaignsEvents> = defineEvents({
  "campaign.created": event<CampaignEventData>(),
  "campaign.updated": event<CampaignEventData>(),
  "campaign.launched": event<CampaignEventData>(),
  "campaign.sent": event<CampaignEventData>(),
  "campaign.cancelled": event<CampaignEventData>(),
  "campaign.test_sent": event<CampaignTestSentEventData>(),
  "campaign_recipient.skipped": event<CampaignRecipientEventData>(),
  "campaign_recipient.bounced": event<CampaignRecipientEventData>(),
  "campaign_recipient.complained": event<CampaignRecipientEventData>(),
  "campaign_recipient.unsubscribed": event<CampaignRecipientEventData>(),
  "campaign_suppression.created": event<CampaignSuppressionEventData>(),
  "campaign_suppression.deleted": event<CampaignSuppressionEventData>(),
  "campaign_conversion.recorded": event<CampaignConversionEventData>(),
});
