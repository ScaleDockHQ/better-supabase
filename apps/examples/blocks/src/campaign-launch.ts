import type {
  BlockTransport,
  CampaignAudiencePreview,
  CampaignSender,
} from "better-supabase/blocks/campaigns";

import { createCampaigns } from "better-supabase/blocks/campaigns";

/** A campaigns client that sends through `sender`. */
export function campaignDesk(
  transport: BlockTransport,
  sender: CampaignSender,
) {
  return createCampaigns({
    transport,
    sender,
    unsubscribe: {
      url: "https://app.example.com/unsubscribe",
      secret: "0123456789abcdef0123456789abcdef",
    },
  });
}

type Desk = ReturnType<typeof campaignDesk>;

/**
 * The confirmation step of a launch dialog: the fresh audience to show, and a
 * test to the sender's own address.
 */
export async function prepareLaunch(desk: Desk, campaignId: string) {
  const preview = await desk
    .previewAudience({ campaignId, refresh: true })
    .orThrow();

  const test = await desk
    .testSend({ campaignId, variables: { firstName: "Test" } })
    .orThrow();

  return { preview, test };
}

/**
 * Launches with the count the sender confirmed. A grown audience comes back as
 * `changed`, so the dialog shows the new preview instead of sending.
 */
export async function confirmLaunch(
  desk: Desk,
  campaignId: string,
  confirmed: CampaignAudiencePreview,
) {
  const launched = await desk.launch({
    campaignId,
    confirmedCount: confirmed.reachable,
  });

  if (launched.ok) {
    return { status: "launched" as const, campaign: launched.data };
  }

  if (launched.error.hint === "CAMPAIGN_AUDIENCE_CHANGED") {
    return { status: "changed" as const };
  }

  throw new Error(launched.error.message);
}
