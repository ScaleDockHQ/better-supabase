import type { BlockOf } from "../define-block.ts";
import type { CampaignsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createCampaigns } from "./campaigns.ts";
import { campaignsEvents } from "./events.ts";
import { campaignListSurface } from "./lists.ts";
import { campaignsSqlOptions } from "./options.ts";
import { campaignInputSchema } from "./schemas.ts";

/** The `campaigns` block's manifest (ADR 0029). */
export const campaignsBlock: BlockOf<
  "campaigns",
  typeof createCampaigns,
  CampaignsEvents
> = defineBlock({
  name: "campaigns",
  schedules: [
    {
      name: "dispatch",
      cron: "* * * * *",
      runs: "dispatch()",
      description:
        "Claims the next recipients of every sending campaign within its throttle, skips the suppressed and the ones without consent, and hands the rest to the sender.",
    },
  ],
  sql: ["campaigns"],
  options: { campaigns: campaignsSqlOptions },
  events: campaignsEvents,
  schemas: { campaign: { input: campaignInputSchema } },
  create: createCampaigns,
  category: "crm",
  entities: {
    campaign: {
      ...campaignListSurface,
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true, update: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds an address back on one channel or every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.",
});
